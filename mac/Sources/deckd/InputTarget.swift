import AppKit
import ApplicationServices
import Foundation

/// 한글을 누가 조합하나.
///
/// 🚨 deckd 의 조합(⌫ 로 지우고 완성 글자를 다시 넣기)은 «터미널»용이다 — 터미널은 조합 중인 글자를 못 받는다.
///    웹 입력칸(cmux 브라우저·Raycast Notes 등)에서는 자모마다 Backspace 와 A 키가 눌린 것으로 보이고,
///    키가 몰려 도착하면 값을 비동기로 되쓰는 폼에서 글자가 사라진다(2026-12-24 재현: scripts/input_lab).
///    → 터미널이 아니면 원래 키를 그대로 넣어 맥 2벌식 입력기가 조합하게 한다. 실제 키보드와 같은 길이다.
enum HangulMode: String { case composer, native }

final class InputTarget {
    /// 앞부분이 같으면 터미널로 본다.
    static let terminals = ["com.cmuxterm.app", "com.mitchellh.ghostty", "com.apple.Terminal", "com.googlecode.iterm2",
                            "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm", "dev.warp.Warp"]
    /// 터미널 앱 안이라도 이 안에 포커스가 있으면 보통 입력칸이다(cmux 브라우저·주소창·검색칸).
    static let fieldRoles: Set<String> = ["AXWebArea", "AXTextField", "AXComboBox", "AXSearchField"]

    /// `~/.config/deckd/hangul` 에 composer / native 를 적으면 고정한다(문제가 생겼을 때 되돌리는 길). 없으면 자동.
    private static var forced: HangulMode? {
        (try? String(contentsOfFile: NSHomeDirectory() + "/.config/deckd/hangul", encoding: .utf8))
            .flatMap { HangulMode(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    private var cached = HangulMode.native
    private var checkedAt = -1e9
    private var lastLabel = "", lastBundle = ""
    /// 확인용 이벤트가 어느 프로세스로 갔나(탭이 채운다).
    private let pidLock = NSCondition()
    private var seenPid: pid_t = 0, seenCount = 0, seenAt = -1e9
    private var movedAt = -1e9     // 포커스가 옮겨 갔을 수 있는 마지막 시각
    /// 마지막 클릭 지점의 창 주인
    private var clickPid: pid_t = 0
    private var tap: CFMachPort?
    /// 확인용 이벤트를 하나 넣는다(Control 떼기, 평소 clearStickyFlags 와 같은 것). InputInjector 가 채운다.
    var poke: (() -> Void)?
    /// 확인용 이벤트의 표식(eventSourceUserData) — 앞서 친 키의 늦은 떼기와 섞이지 않게.
    static let pokeTag: Int64 = 0x4445_434B
    private var pokePid: pid_t = 0, pokeCount = 0

    /// 순수 판정 — 시험용으로 떼어 둔다. roles 는 포커스 요소부터 위로.
    static func decide(bundle: String, roles: [String]) -> HangulMode {
        guard terminals.contains(where: { bundle.hasPrefix($0) }) else { return .native }
        return roles.contains(where: fieldRoles.contains) ? .native : .composer
    }

    /// 포커스가 옮겨 갔을 수 있다(Tab·Return·단축키) — 다음 글자 때 다시 본다.
    func invalidate() { checkedAt = -1e9; clickPid = 0; movedAt = CFAbsoluteTimeGetCurrent() }
    /// 클릭 — 그 자리 맨 앞 창의 주인을 기억한다.
    func clicked(at p: CGPoint) {
        checkedAt = -1e9; clickPid = 0; movedAt = CFAbsoluteTimeGetCurrent()
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in list {
            guard let d = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: d), r.contains(p),
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.05, (w[kCGWindowLayer as String] as? Int ?? 0) < 1000 else { continue }
            clickPid = pid_t(w[kCGWindowOwnerPID as String] as? Int ?? 0); return
        }
    }

    /// 지금 키를 받는 프로세스와 근거. «앞에 있는 앱»은 Raycast Notes 같은 떠 있는 패널에서 틀린다.
    /// [canPoke] = false 는 ⇧ 를 쥔 채일 때 — 확인용 이벤트가 ⇧ 상태를 지운다. 대신 방금 누른 ⇧ 가 간 곳을 쓴다.
    func keyTarget(canPoke: Bool = true) -> (pid_t, String) {
        if !canPoke {
            pidLock.lock(); let p = seenAt > movedAt ? seenPid : 0; pidLock.unlock()
            if p > 0 { return (p, "모디파이어 대상") }
        } else if tap != nil, let poke {
            pidLock.lock()
            let before = pokeCount
            pidLock.unlock()
            poke()
            pidLock.lock()
            let until = Date().addingTimeInterval(0.08)   // 보통 2~15ms, 처음 한 번은 41ms 였다(홈맥 실측)
            while pokeCount == before, pidLock.wait(until: until) {}
            let p = pokeCount == before ? 0 : pokePid
            pidLock.unlock()
            if p > 0 { return (p, "키 대상") }
        }
        if clickPid > 0 { return (clickPid, "클릭한 창") }
        return (NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0, "앞 앱")
    }

    /// 입력 큐에서만 부른다. 글자를 잇는 중에는 부르지 않는다(중간에 방식이 바뀌면 글자가 깨진다).
    func mode(canPoke: Bool = true) -> HangulMode {
        let now = CFAbsoluteTimeGetCurrent()
        if now - checkedAt < 1 { return cached }
        checkedAt = now
        if let f = Self.forced { cached = f; return f }
        let (pid, why) = keyTarget(canPoke: canPoke)
        let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
        var roles: [String]? = []
        if Self.terminals.contains(where: { bundle.hasPrefix($0) }) { roles = Self.focusRoles(pid) }
        // 포커스를 못 읽었는데 같은 앱이면 앞 판정을 그대로 쓴다
        if roles == nil, bundle == lastBundle { return cached }
        lastBundle = bundle
        cached = Self.decide(bundle: bundle, roles: roles ?? [])
        let label = "\(cached.rawValue) \(bundle)"
        if label != lastLabel { lastLabel = label; log("⌨️ 한글 \(cached == .native ? "맥 입력기" : "직접 조합") — \(bundle.isEmpty ? "앱 모름" : bundle)\(roles?.contains("AXWebArea") == true ? " (웹 입력칸)" : "") · 근거 \(why)") }
        return cached
    }

    private static func focusRoles(_ pid: pid_t) -> [String]? {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.1)   // 이 프로세스의 모든 조회에 걸린다
        let deadline = Date().addingTimeInterval(0.25)
        let app = AXUIElementCreateApplication(pid)
        func attr(_ e: AXUIElement, _ k: String) -> CFTypeRef? {
            var v: CFTypeRef?
            return AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success ? v : nil
        }
        // 웹뷰의 접근성 트리는 처음 물을 때 비어 있을 수 있다 — 한 번 더 묻는다.
        for attempt in 0..<2 {
            if let f = attr(app, kAXFocusedUIElementAttribute) {
                var out: [String] = [], e: AXUIElement? = (f as! AXUIElement)
                while let x = e, out.count < 16, Date() < deadline {
                    if let r = attr(x, kAXRoleAttribute) as? String { out.append(r) }
                    if let l = out.last, fieldRoles.contains(l) { break }
                    e = attr(x, kAXParentAttribute).map { $0 as! AXUIElement }
                }
                return out
            }
            if attempt == 0 { _ = attr(app, kAXFocusedWindowAttribute); usleep(30_000) }
        }
        return nil
    }

    /// 듣기 전용 탭으로 «키가 어느 프로세스로 갔나»만 본다. 어떤 키인지는 읽지 않는다. 메인 런루프에서 부른다.
    func startWatchingKeyTarget() {
        guard tap == nil else { return }
        tap = CGEvent.tapCreate(tap: .cgAnnotatedSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                eventsOfInterest: 1 << CGEventType.flagsChanged.rawValue | 1 << CGEventType.keyUp.rawValue, callback: { _, type, e, me in
            let t = Unmanaged<InputTarget>.fromOpaque(me!).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let p = t.tap { CGEvent.tapEnable(tap: p, enable: true) }
            } else {
                let pid = pid_t(e.getIntegerValueField(.eventTargetUnixProcessID))
                let mine = e.getIntegerValueField(.eventSourceUserData) == InputTarget.pokeTag
                t.pidLock.lock(); if mine { t.pokePid = pid; t.pokeCount += 1 }
                t.seenPid = pid; t.seenCount += 1; t.seenAt = CFAbsoluteTimeGetCurrent(); t.pidLock.broadcast(); t.pidLock.unlock()
            }
            return Unmanaged.passUnretained(e)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap else { log("⚠️ 키 대상 확인용 탭을 만들지 못했다 — 앞에 있는 앱으로만 판정한다"); return }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
    }
}

/// INPUT_R(0x21) 수신 — 순서대로 한 번씩만 내보낸다.
///   본문: u32 stream · u32 base(클라가 아직 들고 있는 가장 앞 번호) · u32 seq · 기존 INPUT 배치
///   ACK(0x22): u32 stream · u32 다음에 기다리는 seq
struct ReliableInput {
    private(set) var stream: UInt32 = 0
    private(set) var expected: UInt32 = 1
    private var waiting: [UInt32: Data] = [:]
    /// 순서를 기다리던 것을 버린다(주인이 바뀌거나 세션이 끝날 때) — 나중에 옛 키가 튀어나오지 않게.
    mutating func forget() { lost += waiting.count; waiting = [:] }
    /// 통계: 받은 묶음 · 중복으로 버린 것 · 순서를 기다렸다 살린 것 · 클라가 포기한 것
    private(set) var delivered = 0, duplicates = 0, reordered = 0, lost = 0
    static let window: UInt32 = 1024

    mutating func receive(stream s: UInt32, base: UInt32, seq: UInt32, body: Data) -> [Data] {
        if s != stream { stream = s; expected = base; waiting = [:] }
        var out: [Data] = []
        if base > expected {   // 클라가 포기한 앞 번호는 건너뛴다. 받아 둔 것도 버린다(3초 넘은 옛 키다)
            lost += Int(base - expected)
            waiting = waiting.filter { $0.key >= base }
            expected = base
        }
        if seq < expected || waiting[seq] != nil { duplicates += 1 }
        else if seq - expected < Self.window { if seq != expected { reordered += 1 }; waiting[seq] = body }
        while let d = waiting.removeValue(forKey: expected) { out.append(d); expected += 1 }
        delivered += out.count
        return out
    }
    mutating func takeStats() -> (Int, Int, Int, Int) {
        defer { delivered = 0; duplicates = 0; reordered = 0; lost = 0 }
        return (delivered, duplicates, reordered, lost)
    }
}
