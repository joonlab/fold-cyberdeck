import SwiftUI
import GameController
import Combine

/// 세로에서 아래쪽을 얼마나 쓸지. 칩 하나로 순환한다.
enum InputZone {
    case full, padOnly, off
    var next: InputZone { switch self { case .full: return .padOnly; case .padOnly: return .off; case .off: return .full } }
    var label: String { switch self { case .full: return "KB+PAD"; case .padOnly: return "PAD"; case .off: return "화면만" } }
}

enum DockState { case collapsed, panel, fullKeyboard }

/// 텔레메트리만 따로 — 1초마다 바뀌는 값이 키보드 70개를 다시 그리게 하지 않는다.
final class StatsStore: ObservableObject {
    @Published var stats = DeckStats()
    @Published var log = ""
}

/// 사이버덱 화면의 상태와 입력 라우팅(안드로이드 MainActivity.CyberdeckScreen 의 로직).
@MainActor
final class DeckModel: ObservableObject {
    let client = DeckClient()
    let statsStore = StatsStore()
    let dictation = Dictation()
    let servers = deckServers

    @Published var serverIdx: Int
    @Published var token: String
    @Published var showSetup: Bool
    @Published var endedByUser = false
    /// 붙은 상태(텔레메트리 갱신과 별개로, 바뀔 때만 화면 구조에 알린다)
    @Published private(set) var connected = false
    @Published private(set) var displays: [DisplayInfo] = []

    // 소리 — 맥별로 마지막 선택을 기억한다(UserDefaults `audioMode.<host>`). 표시는 서버의 AUDIO_STATE 기준.
    @Published private(set) var audioPref: AudioMode = .mac
    @Published private(set) var audioSupport: AudioSupport = .unknown
    @Published private(set) var audioState: AudioState?
    /// 이 기기가 맥 소리(Opus)를 못 푼다 — 클라이언트가 «맥에서»로 돌려 놓았다
    @Published private(set) var audioDecodeFailed = false

    // 입력 상태
    @Published var korean = false
    @Published var mods: UInt32 = 0
    /// 하드웨어 키보드로 지금 «쥐고 있는» 모디파이어. 칩의 mods 와 달리 손을 떼면 풀린다.
    @Published var hwMods: UInt32 = 0
    @Published var oneShotShift = false
    private var shiftTapCandidate = false
    let hangul = Hangul()
    @Published var composing = ""
    private var shownComposing = 0

    @Published var zone: InputZone = .full
    @Published var numLayer = false
    @Published var dock: DockState = .collapsed
    @Published var absMode = false
    @Published var tapClick = true
    @Published var invertScroll = false
    let sens: CGFloat = 2.0

    @Published var zoom: CGFloat = 1
    @Published var cx: CGFloat = 0.5
    @Published var cy: CGFloat = 0.5

    /// 하드웨어 키보드·포인터가 붙어 있나(GameController). 붙으면 화면 키보드를 접는다.
    @Published var hwKeyboard = false
    @Published var hwPointer = false

    /// 스트림 뷰 크기(pt)와 화면 배율
    private(set) var streamPt = CGSize.zero
    private var streamScale: CGFloat = 2
    @Published private(set) var viewportPx = (0, 0)

    private var cancellables: Set<AnyCancellable> = []
    private var autoConnectWork: DispatchWorkItem?
    private var lastLayoutKey = ""

    init() {
        let d = UserDefaults.standard
        let idx = QA.server ?? d.integer(forKey: "server")
        serverIdx = max(0, min(deckServers.count - 1, idx))
        let t = TokenStore.load()
        token = t
        showSetup = t.isEmpty || QA.setup
        korean = QA.korean
        numLayer = QA.numLayer

        audioPref = Self.loadAudioPref(host: deckServers[serverIdx].host)
        #if DEBUG
        if let m = QA.audio { audioPref = m }
        #endif
        client.setAudioMode(audioPref)
        client.onStats = { [weak self] s in self?.onStats(s) }
        client.onLog = { [weak self] l in self?.statsStore.log = l }
        dictation.onSegment = { [weak self] said in
            guard let self else { return }
            self.commitComposing()                       // 한글 조합 중이면 먼저 확정 — 섞이면 글자가 깨진다
            self.sendText(said + " ")                    // 마디 사이를 띄운다
        }

        hwKeyboard = QA.hwKeyboard ?? (GCKeyboard.coalesced != nil)
        hwPointer = QA.hwPointer ?? !GCMouse.mice().isEmpty
        let nc = NotificationCenter.default
        if QA.hwKeyboard == nil {
            nc.publisher(for: .GCKeyboardDidConnect).merge(with: nc.publisher(for: .GCKeyboardDidDisconnect))
                .receive(on: RunLoop.main).sink { [weak self] _ in self?.refreshHardware() }.store(in: &cancellables)
        }
        if QA.hwPointer == nil {
            nc.publisher(for: .GCMouseDidConnect).merge(with: nc.publisher(for: .GCMouseDidDisconnect))
                .receive(on: RunLoop.main).sink { [weak self] _ in self?.refreshHardware() }.store(in: &cancellables)
        }
        // 받아쓰는 동안 맥 소리를 줄인다(마이크가 맥 소리를 받아 적지 않게)
        dictation.$listening.removeDuplicates().sink { [weak self] on in self?.client.audio.setDucked(on) }.store(in: &cancellables)
        // 줌·이동 → 서버 크롭
        Publishers.CombineLatest3($zoom, $cx, $cy).removeDuplicates { $0 == $1 }
            .sink { [weak self] z, x, y in
                guard let self, self.connected else { return }
                let v = 1 / z
                self.client.sendView(x: Double(x - v / 2), y: Double(y - v / 2), w: Double(v), h: Double(v))
            }.store(in: &cancellables)
    }

    var server: DeckServer { servers[serverIdx] }

    // MARK: 하드웨어·배치

    private func refreshHardware() {
        hwKeyboard = GCKeyboard.coalesced != nil
        hwPointer = !GCMouse.mice().isEmpty
        lastLayoutKey = ""   // 다음 applyLayout 에서 기본 zone 을 다시 정한다
    }

    /// 배치가 «좁은 화면»인지·하드웨어가 붙었는지가 바뀌면 기본 zone 을 다시 정한다(안드로이드 remember(folded, hwKeyboard)).
    /// 좁은 화면(폴드 접힘 커버·iPhone 세로·Split View) = 패드 우선. 하드웨어 키보드 = 패드만.
    /// iPad 에 하드웨어 키보드와 포인터가 둘 다 붙어 있으면 = 화면만(스트림 최대).
    func applyLayout(compact: Bool) {
        let key = "\(compact)-\(hwKeyboard)-\(hwPointer)"
        guard key != lastLayoutKey else { return }
        lastLayoutKey = key
        if let z = QA.zone { zone = z == "pad" ? .padOnly : z == "off" ? .off : .full; return }
        if hwKeyboard && hwPointer { zone = .off }
        else if compact || hwKeyboard { zone = .padOnly }
        else { zone = .full }
        if let dk = QA.dock { dock = dk == "full" ? .fullKeyboard : dk == "panel" ? .panel : .collapsed }
    }

    // MARK: 연결

    private func onStats(_ s: DeckStats) {
        statsStore.stats = s
        if connected != s.connected { connected = s.connected; scheduleAutoConnect() }
        if audioSupport != s.audioSupport { audioSupport = s.audioSupport }
        if audioState != s.audioState { audioState = s.audioState }
        if audioDecodeFailed != s.audioDecodeFailed { audioDecodeFailed = s.audioDecodeFailed }
        if displays != s.displays {
            let oldCur = displays.first(where: \.isCurrent)?.id
            displays = s.displays
            // 화면이 바뀌면 줌을 전체로 — 옛 화면 기준 좌표로 확대돼 있으면 새 화면의 엉뚱한 곳을 잘라 달라고 하게 된다.
            if displays.first(where: \.isCurrent)?.id != oldCur { resetZoom() }
        }
    }

    func streamLayout(size: CGSize, scale: CGFloat) {
        streamPt = size; streamScale = scale
        let px = (Int(size.width * scale), Int(size.height * scale))
        guard px != viewportPx else { return }
        viewportPx = px
        client.updateViewport(px.0, px.1)
        scheduleAutoConnect()
    }

    func scheduleAutoConnect() {
        autoConnectWork?.cancel()
        guard !QA.noConnect, autoConnectAllowed(token: token, viewportW: viewportPx.0, connected: connected, endedByUser: endedByUser) else { return }
        let w = DispatchWorkItem { [weak self] in
            guard let self, autoConnectAllowed(token: self.token, viewportW: self.viewportPx.0, connected: self.connected, endedByUser: self.endedByUser) else { return }
            self.connectNow()
        }
        autoConnectWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }

    func connectNow() {
        guard !token.isEmpty, viewportPx.0 > 0 else { return }
        client.connect(host: server.host, port: QA.port ?? server.port, token: token, vpW: viewportPx.0, vpH: viewportPx.1)
    }

    /// 붙어 있는 동안 대상을 바꾼다 — 새 대상으로 직접 건다(connect 가 안에서 먼저 끊는다).
    func pickServer(_ i: Int) {
        if i == serverIdx && connected { return }
        endedByUser = false
        serverIdx = i
        UserDefaults.standard.set(i, forKey: "server")
        displays = []
        audioPref = Self.loadAudioPref(host: server.host)
        client.setAudioMode(audioPref)
        if !token.isEmpty && viewportPx.0 > 0 { connectNow() }
    }

    func saveToken(_ t: String) {
        token = t.trimmingCharacters(in: .whitespacesAndNewlines)
        TokenStore.save(token)
        showSetup = false
        endedByUser = false
        if !token.isEmpty { connectNow() }
    }

    func end() { endedByUser = true; client.disconnect() }

    /// 배경으로 갈 때 — 맥 소리를 이 기기로 받는 중이면(모드 B·C) 연결을 두고 영상만 멈춘다(UIBackgroundModes audio).
    /// 그 밖에는 지금처럼 접는다.
    private var keptForAudio = false
    func onBackground() {
        releaseHwMods(); dictation.stop()
        if audioPref != .mac && client.isPlayingAudio { keptForAudio = true; client.setVideoSuspended(true) }
        else { keptForAudio = false; client.pause() }
    }
    func onForeground() {
        if keptForAudio { keptForAudio = false; client.setVideoSuspended(false); client.resumeIfStale() } else { client.resume() }
    }

    // MARK: 소리

    nonisolated static func audioPrefKey(host: String) -> String { "audioMode.\(host)" }
    nonisolated static func loadAudioPref(host: String, defaults: UserDefaults = .standard) -> AudioMode {
        AudioMode(rawValue: UInt8(clamping: defaults.integer(forKey: audioPrefKey(host: host)))) ?? .mac
    }
    nonisolated static func saveAudioPref(_ m: AudioMode, host: String, defaults: UserDefaults = .standard) {
        defaults.set(Int(m.rawValue), forKey: audioPrefKey(host: host))
    }

    /// 지금 서버에 적용된 모드(AUDIO_STATE). 아직 못 받았으면 nil.
    var audioApplied: AudioMode? { audioState.flatMap { AudioMode(rawValue: $0.mode) } }
    /// 원한 값과 적용된 값이 다르다(보내는 중이거나 서버가 못 들어줬다)
    var audioPending: Bool {
        guard audioSupport.canStream, !audioDecodeFailed else { return false }
        return (audioApplied ?? .mac) != audioPref
    }

    func setAudio(_ m: AudioMode) {
        audioPref = m
        Self.saveAudioPref(m, host: server.host)
        client.setAudioMode(m)
    }

    /// 칩 글: 적용된 모드 기준. 원한 값과 다르면 «…», 서버가 못 들어줬으면 «!».
    var audioChipLabel: String {
        let shown = audioApplied ?? (audioSupport.canStream ? .mac : audioPref)
        var t = (audioPending ? audioPref : shown).chipLabel
        if audioPending { t += "…" }
        if audioDecodeFailed { t += "!" }
        else if let st = audioState, st.flags & (AudioState.muteFailed | AudioState.unavailable) != 0 { t += "!" }
        return t
    }

    /// 사람이 읽는 지금 상태(메뉴·설정 아래 줄)
    var audioStatusText: String {
        switch audioSupport {
        case .unknown: return "접속하면 이 맥이 소리를 보낼 수 있는지 안다. 고른 값은 \(server.name) 에 붙을 때 쓴다."
        case .unsupported: return "이 맥의 deckd 는 소리를 보내지 못한다(옛 버전이거나 --no-audio). 소리는 맥에서만 난다."
        case .supported(let canMute):
            var t: [String] = []
            if audioDecodeFailed { t.append("⚠️ 이 기기가 맥 소리를 풀지 못해 맥에서 나게 돌려 놓았다(다시 고르면 한 번 더 시도)") }
            if let st = audioState {
                let m = AudioMode(rawValue: st.mode) ?? .mac
                t.append("적용: \(m.title)")
                if st.flags & AudioState.streaming != 0 { t.append("전송 중 \(st.kbps)kbps") }
                if st.flags & AudioState.macMuted != 0 { t.append("맥 조용함") }
                if st.flags & AudioState.muteFailed != 0 { t.append("⚠️ 맥 음소거를 못 했다") }
                if st.flags & AudioState.unavailable != 0 { t.append("⚠️ 서버가 지금 소리를 못 보낸다") }
            } else if audioPref != .mac { t.append("서버에 알리는 중…") }
            if !canMute { t.append("이 맥은 출력 음소거를 못 한다 — «이 기기로»여도 맥에서도 소리가 난다") }
            return t.joined(separator: " · ")
        }
    }

    // MARK: 보내기

    func send(_ build: (inout InputBatch) -> Void) {
        var b = InputBatch(); build(&b); client.sendInput(b)
    }

    /// 긴 글(받아쓰기)은 한 패킷(1184바이트)에 안 들어갈 수 있다 → 글자 경계에서 나눠 보낸다.
    func sendText(_ s: String) {
        var chunk = ""
        for ch in s {
            if (chunk + String(ch)).utf8.count > 900 { let c = chunk; send { $0.text(c) }; chunk = "" }
            chunk.append(ch)
        }
        if !chunk.isEmpty { let c = chunk; send { $0.text(c) } }
    }

    /// 🚨 조합 중인 글자도 맥에 바로 넣는다 — 바뀌면(안→않) ⌫ 로 지우고 다시 넣는다. 맥에는 늘 확정 글자만 간다.
    private func showComposing(_ out: String) {
        let now = hangul.composing
        let back = shownComposing
        let put = out + now
        send { b in
            for _ in 0..<back { b.key(true, MacKey.delete, 0); b.key(false, MacKey.delete, 0) }
            if !put.isEmpty { b.text(put) }
        }
        shownComposing = now.count
        composing = now
    }
    /// 조합을 끝낸다 — 글자는 이미 맥에 들어가 있으니 보낼 것은 없다.
    func commitComposing() { hangul.finish(); composing = ""; shownComposing = 0 }

    // ── 클릭 — 켜 둔 모디파이어(⌘·opt·^·⇧)를 그 클릭에 싣는다. ⇧ 는 한 번 쓰면 풀린다.
    var clickFlags: UInt32 { (mods | hwMods) & MacFlags.clickMask }
    private func consumeShift() { if mods & MacFlags.shift != 0 { mods &= ~MacFlags.shift } }
    func click() {
        commitComposing()
        let f = clickFlags
        send { $0.mouse(true, 0, f); $0.mouse(false, 0, f) }
        consumeShift()
    }
    func button(_ b: UInt8, down: Bool) {
        let f = clickFlags
        send { $0.mouse(down, b, f) }
        if !down { consumeShift() }
    }

    // MARK: 확대

    /// 스트림 핀치·트랙패드 핀치·하드웨어 트랙패드 핀치가 **같은 함수**를 쓴다.
    func applyZoom(_ change: CGFloat, _ fx: CGFloat, _ fy: CGFloat) {
        let nz = max(1, min(6, zoom * change))
        let v = 1 / nz
        zoom = nz
        cx = max(v / 2, min(1 - v / 2, cx - fx * v))
        cy = max(v / 2, min(1 - v / 2, cy - fy * v))
    }
    func resetZoom() { zoom = 1; cx = 0.5; cy = 0.5 }

    // MARK: 디스플레이

    var displayName: String? { displays.count >= 2 ? (displays.first(where: \.isCurrent)?.shortLabel ?? "?") : nil }
    func nextDisplay() {
        guard displays.count >= 2 else { return }
        let i = displays.firstIndex(where: \.isCurrent) ?? -1
        client.selectDisplay(displays[(i + 1 + displays.count) % displays.count].id)
    }

    /// 맥 제스처 단축키 — 방향키는 Control 만으로 안 먹고 Fn 이 필요하다(실측).
    func macGesture(_ code: UInt16) {
        let f = MacFlags.control | MacFlags.fn
        send { $0.key(true, code, f); $0.key(false, code, f) }
    }

    /// 하드웨어 키보드가 iPadOS 에 먼저 뺏기는 조합을 화면 버튼으로 보낸다(⌘Tab · ⌘Space · ^Space).
    func sendCombo(_ code: UInt16, _ flags: UInt32, modKey: UInt16? = nil) {
        send { b in
            if let m = modKey { b.key(true, m, flags) }
            b.key(true, code, flags); b.key(false, code, flags)
            if let m = modKey { b.key(false, m, 0) }
        }
    }

    // MARK: 화면 키보드

    func onKey(_ k: KeyDef) {
        switch k.action {
        case .mod(let flag): mods ^= flag
        case .hanYeong: commitComposing(); korean.toggle(); dictation.retarget(korean ? "ko-KR" : "en-US")
        case .numLayer: numLayer.toggle()
        case .ch(let c):
            let shift = mods & MacFlags.shift != 0
            let cmdish = mods & (MacFlags.command | MacFlags.control | MacFlags.option) != 0
            if korean && !cmdish {
                let raw: Character = shift ? Character(c.uppercased()) : c
                if let jamo = Hangul.jamoFor(raw) {
                    showComposing(hangul.input(jamo))
                    if shift { mods &= ~MacFlags.shift }
                    return
                }
                commitComposing()
            }
            if cmdish {
                if let vk = MacKey.forChar(c) {
                    let flags = mods | (shift ? MacFlags.shift : 0)
                    send { $0.key(true, vk.0, flags); $0.key(false, vk.0, flags) }
                }
            } else {
                // 글자는 항상 유니코드 — 키코드는 맥 IME 가 재해석한다
                let out = String(shift ? MacKey.shiftChar(c) : c)
                send { $0.text(out) }
            }
            if shift { mods &= ~MacFlags.shift }
        case .vk(let code):
            if code == MacKey.delete && hangul.hasComposing { hangul.backspace(); showComposing(""); return }
            commitComposing()      // 방향키·Tab·Enter… — 커서가 옮겨 가니 조합은 여기서 끝
            let m = mods
            send { $0.key(true, code, m); $0.key(false, code, m) }
            if mods & MacFlags.shift != 0 { mods &= ~MacFlags.shift }
        }
    }

    // MARK: 칩

    var chips: [ChipSpec] {
        let all: [ChipSpec?] = [
            ChipSpec(id: "SP<", label: "SP<"), ChipSpec(id: "SP>", label: "SP>"),
            ChipSpec(id: "MC", label: "MC"), ChipSpec(id: "앱창", label: "앱창"),
            ChipSpec(id: "zone", label: zone.label, on: zone != .off),
            ChipSpec(id: "abs", label: "ABS", on: absMode),
            ChipSpec(id: "han", label: "한/영", on: korean),
            ChipSpec(id: "tap", label: "TAP", on: tapClick),
            // 소리 — 이 맥이 소리를 보낼 수 있을 때만 보인다(옛 deckd 면 숨긴다). 탭하면 메뉴(SoundChip).
            audioSupport.canStream ? ChipSpec(id: "snd", label: audioChipLabel, on: (audioApplied ?? .mac) != .mac) : nil,
            ChipSpec(id: "cmd", label: "⌘", on: mods & MacFlags.command != 0),
            ChipSpec(id: "opt", label: "opt", on: mods & MacFlags.option != 0),
            ChipSpec(id: "zoom", label: zoom > 1.02 ? String(format: "⤢%.1fx", zoom) : "⤢1x", on: zoom > 1.02),
            ChipSpec(id: "invert", label: "↕반전", on: invertScroll),
            ChipSpec(id: "sync", label: "SYNC"),
            ChipSpec(id: "end", label: "END"),
        ]
        var c = all.compactMap { $0 }
        // iPadOS 가 하드웨어 키보드에서 먼저 가져가는 조합의 대체 버튼(키보드가 붙었을 때만 보인다)
        if hwKeyboard {
            c.insert(contentsOf: [ChipSpec(id: "cmdtab", label: "⌘⇥"), ChipSpec(id: "cmdspace", label: "⌘␣"),
                                  ChipSpec(id: "inputsrc", label: "^␣입력")], at: 4)
        }
        return c
    }

    func onChip(_ id: String) {
        switch id {
        case "SP<": macGesture(MacKey.left)
        case "SP>": macGesture(MacKey.right)
        case "MC": macGesture(MacKey.up)
        case "앱창": macGesture(MacKey.down)
        case "zone": zone = zone.next
        case "abs": absMode.toggle()
        case "han": commitComposing(); korean.toggle(); dictation.retarget(korean ? "ko-KR" : "en-US")
        case "tap": tapClick.toggle()
        case "cmd": mods ^= MacFlags.command
        case "opt": mods ^= MacFlags.option
        case "invert": invertScroll.toggle()
        case "sync": client.requestKeyframe()
        case "end": end()
        case "zoom":
            if zoom < 1.3 { zoom = 1.5 } else if zoom < 1.8 { zoom = 2 } else if zoom < 2.5 { zoom = 3 } else { resetZoom() }
        case "cmdtab": sendCombo(MacKey.tab, MacFlags.command, modKey: MacKey.command)
        case "cmdspace": sendCombo(MacKey.space, MacFlags.command, modKey: MacKey.command)
        case "inputsrc": sendCombo(MacKey.space, MacFlags.control)    // deckd 가 TIS 로 입력 소스를 바꾼다
        default: break
        }
    }

    // MARK: 받아쓰기

    func toggleMic() { dictation.toggle(korean ? "ko-KR" : "en-US") }
    var micNote: String { dictation.listening ? (dictation.engine == .onDevice ? "기기" : "망") : "" }

    // MARK: 스트림·트랙패드 좌표

    /// 스트림 뷰 좌표(pt) → 맥 스트림 픽셀. 영상 밖(레터박스)이면 nil.
    func toStream(_ p: CGPoint) -> (Int, Int)? {
        let (sw, sh) = client.streamSize
        guard sw > 0, sh > 0, streamPt.width > 0 else { return nil }
        let scale = min(streamPt.width / CGFloat(sw), streamPt.height / CGFloat(sh))
        let ox = (streamPt.width - CGFloat(sw) * scale) / 2
        let oy = (streamPt.height - CGFloat(sh) * scale) / 2
        let x = Int((p.x - ox) / scale), y = Int((p.y - oy) / scale)
        return (0..<sw).contains(x) && (0..<sh).contains(y) ? (x, y) : nil
    }

    // MARK: 하드웨어 키보드 (input/HwKeys) — 화면 키보드와 같은 규칙, 모디파이어만 «쥐고 뗀다»

    private var repeatTimer: Timer?
    private var repeatUsage = -1

    /// true = 맥으로 보냈다. 토큰 입력창이 떠 있으면 거기 쳐야 하므로 false.
    func hwKey(usage: Int, down: Bool, flags: UIKeyModifierFlags) -> Bool {
        if showSetup { return false }
        if usage == HwKeys.capsLockUsage { return true }   // 대소문자만 — 잠금 상태는 modifierFlags 로 본다
        if let m = HwKeys.mods[usage] {
            let cmdHeld = hwMods & MacFlags.command != 0
            if m.flag == MacFlags.shift {
                if down { shiftTapCandidate = cmdHeld }
                else if shiftTapCandidate && cmdHeld { oneShotShift = true }
            } else { shiftTapCandidate = false }
            if m.flag == MacFlags.command && !down { oneShotShift = false }
            hwMods = down ? (hwMods | m.flag) : (hwMods & ~m.flag)
            if down && m.flag & (MacFlags.command | MacFlags.control | MacFlags.option) != 0 { commitComposing() }
            let held = hwMods
            send { $0.key(down, m.mac, held) }
            return true
        }
        if usage == HwKeys.langKeyUsage {
            if down { commitComposing(); sendCombo(MacKey.space, MacFlags.control) }
            return true
        }
        guard let k = HwKeys.keys[usage] else { return false }
        if !down {
            if repeatUsage == usage { repeatTimer?.invalidate(); repeatTimer = nil; repeatUsage = -1 }
            return true
        }
        // 떼기 이벤트를 놓쳤어도 여기서 맞춘다 — UIKey.modifierFlags 가 «지금 쥔» 모디파이어를 정확히 준다
        hwMods = HwKeys.macFlags(flags)
        shiftTapCandidate = false
        var f = hwMods | mods | (oneShotShift ? MacFlags.shift : 0)
        oneShotShift = false
        if flags.contains(.alphaShift) && HwKeys.isLetter(usage) &&
            f & (MacFlags.command | MacFlags.control | MacFlags.option) == 0 { f |= MacFlags.shift }
        // 🚨 물리 키보드는 글자도 **키코드**로 보낸다 — 조합은 맥(deckd·입력기)이 한다.
        commitComposing()
        let g = f | HwKeys.extraFlags(k.mac)
        let fire = { [weak self] in self?.send { $0.key(true, k.mac, g); $0.key(false, k.mac, g) } }
        fire()
        consumeShift()
        // iOS 는 키를 꾹 눌러도 반복 이벤트를 주지 않는다 — 합성 키는 맥도 반복해 주지 않으므로 여기서 반복한다.
        repeatTimer?.invalidate()
        repeatUsage = usage
        repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.42, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.repeatUsage == usage else { return }
                self.repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.055, repeats: true) { _ in
                    Task { @MainActor in fire() }
                }
            }
        }
        return true
    }

    /// 창이 포커스를 잃으면 쥔 모디파이어를 맥에서도 놓는다 — 떼는 이벤트가 우리에게 안 온다.
    func releaseHwMods() {
        repeatTimer?.invalidate(); repeatTimer = nil; repeatUsage = -1
        guard hwMods != 0 else { return }
        hwMods = 0
        send { $0.key(false, MacKey.command, 0) }   // 모디파이어 하나를 flags=0 으로 떼면 맥이 전부 놓는다
    }

    var badgeMods: UInt32 { mods | hwMods | (oneShotShift ? MacFlags.shift : 0) }
}
