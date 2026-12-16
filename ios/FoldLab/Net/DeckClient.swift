import Foundation
import Darwin
import os
import QuartzCore

struct DeckStats: Equatable {
    var bitrateBps: Int = 0
    var fps: Int = 0
    var encodeMs: Int = 0
    var netMs: Int = 0
    var streamW: Int = 0
    var streamH: Int = 0
    var lostFragments: Int = 0
    var connected = false
    /// 맥이 알려 준 디스플레이 목록(DISPLAYS). 옛 deckd 면 비어 있다.
    var displays: [DisplayInfo] = []
    var decodeMs: Int = 0
    var note: String = ""
    /// 이 맥이 소리를 보낼 수 있나(WELCOME 꼬리). 옛 deckd 면 .unsupported
    var audioSupport: AudioSupport = .unknown
    /// 서버가 마지막으로 알려 준 소리 상태(AUDIO_STATE). 화면 표시는 이것 기준.
    var audioState: AudioState? = nil
    /// 지터 버퍼에 쌓인 소리(ms) · 목표(ms) · 초당 받은 AUDIO 패킷
    var audioBufMs: Int = 0
    var audioTargetMs: Int = 0
    var audioPps: Int = 0
    /// 이 기기가 Opus 를 못 푼다 — 소리를 «맥에서»로 돌려 놓았다
    var audioDecodeFailed = false
}

/// 끊겨 있을 때 자동으로 다시 붙을지. END 로 끊었으면 「접속」을 누를 때까지 붙지 않는다.
func autoConnectAllowed(token: String, viewportW: Int, connected: Bool, endedByUser: Bool) -> Bool {
    !token.trimmingCharacters(in: .whitespaces).isEmpty && viewportW > 0 && !connected && !endedByUser
}

/// QA 안전장치. 실행 인자로만 켠다(시뮬레이터 QA).
/// - observeOnly: INPUT 패킷을 **아예 안 보내고**, PING 본문을 8바이트로 줄여 deckd 가 버튼을 «대조해 풀지» 않게 한다.
/// - allowedHosts: 이 목록 밖의 주소로는 어떤 패킷도 보내지 않는다(접속·PING 프로브 모두).
enum QAGuard {
    static let observeOnly: Bool = UserDefaults.standard.bool(forKey: "qaObserve")
    static let allowedHosts: Set<String>? = {
        guard let s = UserDefaults.standard.string(forKey: "qaAllowHosts"), !s.isEmpty else { return nil }
        return Set(s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
    }()
    static func allows(_ host: String) -> Bool { allowedHosts?.contains(host) ?? true }
    /// 테스트·로그용 — 막힌 INPUT 개수
    static var blockedInputs = 0
}

/// 붙은 UDP 소켓. 받기 버퍼 크기(SO_RCVBUF)를 직접 정해야 해서 BSD 소켓을 쓴다 —
/// 키프레임은 100~200KB 가 한 번에 쏟아지고, 버퍼가 작으면 그 프레임만 통째로 날아가 «수신은 되는데 화면은 검은» 상태가 된다.
/// (Network.framework 의 NWConnection 은 받기 버퍼 크기를 정할 길이 없다.)
final class UDPSocket {
    let fd: Int32
    init?(host: String, port: UInt16, recvBuffer: Int = 4 << 20, timeoutMs: Int = 500) {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_DGRAM, ai_protocol: IPPROTO_UDP,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &res) == 0, let ai = res else { return nil }
        defer { freeaddrinfo(res) }
        let s = socket(ai.pointee.ai_family, ai.pointee.ai_socktype, ai.pointee.ai_protocol)
        guard s >= 0 else { return nil }
        var rb = Int32(recvBuffer)
        setsockopt(s, SOL_SOCKET, SO_RCVBUF, &rb, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: timeoutMs / 1000, tv_usec: Int32((timeoutMs % 1000) * 1000))
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var one: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        guard Darwin.connect(s, ai.pointee.ai_addr, ai.pointee.ai_addrlen) == 0 else { Darwin.close(s); return nil }
        fd = s
    }
    var effectiveRecvBuffer: Int {
        var v: Int32 = 0; var l = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_RCVBUF, &v, &l); return Int(v)
    }
    @discardableResult
    func send(_ d: Data) -> Bool { d.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, d.count, 0) } == d.count }
    /// 받은 바이트 수. 타임아웃이면 0, 소켓이 닫혔으면 -1.
    func recv(into buf: UnsafeMutableRawPointer, cap: Int) -> Int {
        let n = Darwin.recv(fd, buf, cap, 0)
        if n >= 0 { return n }
        // ECONNREFUSED: connected UDP 가 받은 ICMP(서버 재시작 중 등) — 일시적이니 계속 기다린다
        return (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR || errno == ECONNREFUSED) ? 0 : -1
    }
    func close() { Darwin.close(fd) }
}

/// deckd 와 말하는 UDP 클라이언트(안드로이드 net/DeckClient.kt 와 같은 동작).
///
/// «보냈다 ≠ 상대가 들고 있다» — 연결 판정은 «WELCOME 을 받았다 + 최근 2.5초 안에 STATS 가 왔다».
/// 상태는 전부 직렬 큐 `q` 에서만 만진다. 송신은 별도 직렬 큐(순서 보장 — keyDown/keyUp 이 뒤집히면 키가 눌린 채 남는다).
final class DeckClient {
    private let q = DispatchQueue(label: "deck.client")
    private let sendQ = DispatchQueue(label: "deck.sender")
    private var sock: UDPSocket?
    private var receiver: Thread?
    private var gen = 0
    private var tag = Data(count: 8)
    private var host = ""
    private var port: UInt16 = 0

    var onStats: ((DeckStats) -> Void)?
    var onLog: ((String) -> Void)?

    private(set) lazy var decoder = H264Decoder(onNeedKeyframe: { [weak self] in self?.requestKeyframe() })

    private var streamW = 0, streamH = 0
    private var lastStats: CFTimeInterval = 0
    private var sessionId: UInt32 = 0
    private var gotWelcome = false
    private var rxBytes = 0
    private var lostFrames = 0
    private var nackSent = 0
    private var netMs = 0
    private var srvFps = 0, srvEncMs = 0
    private var displays: [DisplayInfo] = []
    private var viewportW = 0, viewportH = 0
    private var buttonMask: UInt8 = 0
    private var timers: [DispatchSourceTimer] = []

    // 소리(AUDIO_MODE·AUDIO·AUDIO_STATE) — README «소리» 절
    let audio = AudioPlayer()
    private var desiredAudio: AudioMode = .mac
    /// 이 기기가 Opus 를 못 풀면 원한 값과 상관없이 «맥에서»로 둔다(맥 음소거 + 기기 무음을 막는다)
    private var audioDecodeFailed = false
    private var effectiveAudio: AudioMode { audioDecodeFailed ? .mac : desiredAudio }
    private var audioSupport: AudioSupport = .unknown
    private var audioState: AudioState?
    private var audioSeq = AudioSeqTracker()
    private var lastAudioModeSentAt: CFTimeInterval = 0
    private var lastAudioAt: CFTimeInterval = 0
    private var audioRx = 0, audioRxTotal = 0
    private var audioLogTick = 0
    /// 배경에서 소리만 받는 중 — 영상 패킷은 버린다(배경에서는 VideoToolbox 세션이 깨진다)
    private var videoSuspended = false

    /// 재조립 중인 프레임. UDP 라 조각이 뒤섞이거나 사라진다 — 오래된 것은 버린다.
    private final class Pending {
        let count: Int, key: Bool
        var parts: [Data?]
        var have = 0
        let bornAt = DeckClient.nowMs()
        var nacks = 0
        var lastNackAt: Int64 = 0
        init(count: Int, key: Bool) { self.count = count; self.key = key; parts = Array(repeating: nil, count: count) }
    }
    private var pending: [UInt32: Pending] = [:]
    private var lastCompleted: UInt32 = 0
    private var lastKeyRequestFor: UInt32 = 0
    private var lastKeyReqAt: Int64 = 0

    /// 화면 좌표 환산용 — 메인에서 읽는다.
    private let sizeLock = NSLock()
    private var _streamSize = (0, 0)
    var streamSize: (Int, Int) { sizeLock.lock(); defer { sizeLock.unlock() }; return _streamSize }

    private var last: (String, UInt16, String, Int, Int)?

    static func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    // MARK: 공개

    /// 앱이 배경으로 가면 접는다(돌아오면 그대로 다시 붙는다).
    func pause() { q.async { if self.last != nil { self.disconnectLocked(keepLast: true) } } }
    func resume() { q.async { if let l = self.last { self.connectLocked(l.0, l.1, l.2, l.3, l.4) } } }

    func connect(host: String, port: UInt16, token: String, vpW: Int, vpH: Int) {
        q.async { self.connectLocked(host, port, token, vpW, vpH) }
    }
    func disconnect() { q.async { self.disconnectLocked(keepLast: false) } }

    func updateViewport(_ w: Int, _ h: Int) {
        q.async {
            guard w != self.viewportW || h != self.viewportH else { return }
            self.viewportW = w; self.viewportH = h
            guard self.gotWelcome else { return }
            var b = ByteWriter(); b.u16(UInt16(clamping: w)); b.u16(UInt16(clamping: h))
            self.send(.resize, b.data)
        }
    }

    func sendInput(_ batch: InputBatch) {
        guard !batch.isEmpty else { return }
        if QAGuard.observeOnly { QAGuard.blockedInputs += 1; return }   // 🚨 QA: 맥에 입력을 절대 넣지 않는다
        q.async {
            self.buttonMask = (self.buttonMask | batch.maskSet) & ~batch.maskClear
            self.send(.input, batch.toBytes())
        }
    }

    /// «맥 화면의 어느 사각형을 보고 있는지»(디스플레이 대비 0..1). 서버가 그 영역만 원본 픽셀로 잘라 보낸다.
    func sendView(x: Double, y: Double, w: Double, h: Double) {
        q.async {
            guard self.gotWelcome else { return }
            func n(_ v: Double) -> UInt16 { UInt16(max(0, min(65535, Int(max(0, min(1, v)) * 65535)))) }
            var b = ByteWriter(); b.u16(n(x)); b.u16(n(y)); b.u16(n(w)); b.u16(n(h))
            self.send(.view, b.data)
        }
    }

    func requestKeyframe() { q.async { if self.gotWelcome { self.send(.keyframeRequest, Data()) } } }

    /// 소리를 어디서 낼지. 붙어 있고 이 맥이 소리를 지원하면 바로 보낸다. 끊겨 있으면 다음 WELCOME 때 보낸다.
    func setAudioMode(_ m: AudioMode) {
        q.async {
            self.desiredAudio = m
            if self.audioDecodeFailed { self.audioDecodeFailed = false; self.audio.clearDecoderFailure() }   // 다시 고르면 한 번 더 시도
            if m == .mac { self.stopAudio() }
            guard self.gotWelcome else { return }
            self.maybeSendAudioMode(force: true)
        }
    }

    /// 지금 소리를 받아 재생하는 중인가(배경 전환 판단용) — 최근 2초 안에 AUDIO 를 받았다.
    var isPlayingAudio: Bool { q.sync { effectiveAudio != .mac && CACurrentMediaTime() - lastAudioAt < 2 } }

    /// 배경에 있는 동안 영상은 버리고 소리만 받는다(UIBackgroundModes audio). 돌아오면 키프레임부터 다시.
    func setVideoSuspended(_ on: Bool) {
        q.async {
            guard self.videoSuspended != on else { return }
            self.videoSuspended = on
            self.pending.removeAll()
            if on { self.decoder.release() } else { self.decoder.reset() }
            self.log(on ? "배경 — 영상은 멈추고 소리만 받는다" : "앞으로 — 영상 다시")
        }
    }

    /// 앞으로 돌아왔을 때 — 배경에서 연결을 두었어도 그 사이 수신이 끊겼으면(소켓 오류·서버 무응답) 다시 붙는다.
    func resumeIfStale() {
        q.async {
            guard let l = self.last else { return }
            let stale = self.sock == nil || self.receiver?.isFinished == true || (self.gotWelcome && CACurrentMediaTime() - self.lastStats > 2.5)
            if stale { self.log("앞으로 — 연결이 끊겨 있어 다시 붙는다"); self.connectLocked(l.0, l.1, l.2, l.3, l.4) }
        }
    }

    /// 이 맥 화면을 보여 달라. 서버는 자기 목록에 있는 id 만 받는다.
    func selectDisplay(_ id: UInt32) {
        q.async {
            guard self.gotWelcome else { return }
            var b = ByteWriter(); b.u32(id); self.send(.selectDisplay, b.data)
        }
    }

    // MARK: 내부 (q 위에서만)

    private func connectLocked(_ h: String, _ p: UInt16, _ token: String, _ vw: Int, _ vh: Int) {
        disconnectLocked(keepLast: true)
        last = (h, p, token, vw, vh)
        viewportW = vw; viewportH = vh
        tag = Packet.tokenTag(token)
        guard QAGuard.allows(h) else { log("QA: \(h) 는 허용 목록 밖 — 접속하지 않음"); return }
        guard let s = UDPSocket(host: h, port: p) else { log("접속 실패: 소켓"); return }
        host = h; port = p
        sock = s
        gen += 1
        let g = gen
        os_log("수신버퍼 요청 %d → 실효 %d", 4 << 20, s.effectiveRecvBuffer)
        log("→ \(h):\(p) 로 HELLO")
        sendHello()
        let t = Thread { [weak self] in self?.recvLoop(s, gen: g) }
        t.name = "deck-recv"; t.qualityOfService = .userInteractive
        t.start(); receiver = t
        timers.append(timer(1.0) { [weak self] in self?.keepAlive() })
        timers.append(timer(1.0, initialDelay: 1.0) { [weak self] in self?.statsTick() })
    }

    private func disconnectLocked(keepLast: Bool) {
        if !keepLast { last = nil }
        if gotWelcome, let s = sock { s.send(Packet.frame(.bye, tokenTag: tag, body: Data())) }
        timers.forEach { $0.cancel() }; timers.removeAll()
        gen += 1
        // 소켓은 수신 스레드가 빠져나가며 닫는다 — 여기서 닫으면 같은 fd 번호를 새 소켓이 받아 옛 스레드가 그 패킷을 먹는다.
        sock = nil
        receiver = nil
        gotWelcome = false
        buttonMask = 0
        sessionId = 0
        displays = []
        lastStats = 0
        streamW = 0; streamH = 0
        setStreamSize(0, 0)
        pending.removeAll()
        decoder.release()
        videoSuspended = false
        audioSupport = .unknown
        audioState = nil
        stopAudio()
        if !keepLast { emit(DeckStats(connected: false)) }
    }

    private func stopAudio() {
        audioSeq.reset(session: sessionId)
        audio.flush()
        audio.stop()
        lastAudioAt = 0
    }

    private func maybeSendAudioMode(force: Bool = false) {
        guard let m = audioModeToSend(desired: effectiveAudio, support: audioSupport, state: audioState) ?? (force && audioSupport.canStream ? effectiveAudio : nil) else { return }
        let now = CACurrentMediaTime()
        if !force && now - lastAudioModeSentAt < audioModeRetryInterval(state: audioState) { return }
        lastAudioModeSentAt = now
        send(.audioMode, audioModeBody(m))
        os_log("AUDIO_MODE → %d", m.rawValue)
    }

    private func timer(_ every: Double, initialDelay: Double = 0, _ f: @escaping () -> Void) -> DispatchSourceTimer {
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + initialDelay, repeating: every)
        t.setEventHandler(handler: f)
        t.resume()
        return t
    }

    private func send(_ type: PacketType, _ body: Data) {
        guard let s = sock else { return }
        if type == .input && QAGuard.observeOnly { return }
        let pkt = Packet.frame(type, tokenTag: tag, body: body)
        sendQ.async { if !s.send(pkt) { os_log("send 실패 errno=%d", errno) } }
    }

    private func sendHello() {
        var b = ByteWriter(); b.u16(UInt16(clamping: viewportW)); b.u16(UInt16(clamping: viewportH)); b.u16(420)
        send(.hello, b.data)
    }

    private func keepAlive() {
        if !gotWelcome { sendHello() }
        // 버튼 «떼기» 패킷이 유실되면 맥에서 그 버튼이 눌린 채 남는다 → 매초 «내가 믿는 버튼 상태»를 같이 보낸다.
        // QA(observeOnly)에서는 앞 8바이트만 — 버튼 바이트가 있으면 deckd 가 그 값으로 버튼을 «풀어» 버린다.
        var b = ByteWriter(); b.u64(UInt64(Self.nowMs()))
        if !QAGuard.observeOnly { b.u8(buttonMask) }
        send(.ping, b.data)
        if gotWelcome { maybeSendAudioMode() }
        // 소리가 5초 넘게 안 오면 재생기를 접는다(세션을 놓는다). 다음 AUDIO 가 오면 다시 켠다.
        if lastAudioAt > 0 && CACurrentMediaTime() - lastAudioAt > 5 {
            lastAudioAt = 0; audio.flush(); audio.stop(); audioSeq.reset(session: sessionId)
            log("소리가 5초간 안 온다 — 재생을 접는다")
        }
    }

    private func recvLoop(_ s: UDPSocket, gen g: Int) {
        let cap = 65535
        let buf = UnsafeMutableRawPointer.allocate(byteCount: cap, alignment: 1)
        defer { buf.deallocate(); s.close() }
        while true {
            let n = s.recv(into: buf, cap: cap)
            if n < 0 {
                // 소켓 오류로 수신이 끝난다 — 아직 현재 연결이면 소켓을 놓고(닫힌 fd 로 보내지 않게) 1초 뒤 다시 붙는다
                let e = errno
                q.sync {
                    guard self.gen == g else { return }
                    self.sock = nil; self.gotWelcome = false
                    self.log("수신 오류 errno=\(e) — 1초 뒤 다시 붙는다")
                    self.q.asyncAfter(deadline: .now() + 1) { [weak self] in
                        guard let self, self.gen == g, let l = self.last else { return }
                        self.connectLocked(l.0, l.1, l.2, l.3, l.4)
                    }
                }
                return
            }
            if n == 0 { if q.sync(execute: { self.gen != g }) { return } else { continue } }
            let d = Data(bytes: buf, count: n)
            q.async { [weak self] in
                guard let self, self.gen == g else { return }
                self.handle(d)
            }
        }
    }

    private func handle(_ d: Data) {
        guard let (type, off) = Packet.parse(d, expectedTag: tag) else { return }
        rxBytes += d.count
        switch type {
        case .welcome: handleWelcome(d, off)
        case .video: if !videoSuspended { handleVideo(d, off) }
        case .audio: handleAudio(d, off)
        case .audioState:
            if let st = AudioState.decode(d, offset: off) {
                audioState = st
                maybeSendAudioMode()
            }
        case .stats: handleStats(d, off)
        case .displays: if let l = DisplayList.decode(d, offset: off) { displays = l }
        case .pong:
            var r = ByteReader(d, offset: off)
            if let t = r.u64() { netMs = max(0, min(9999, Int(Self.nowMs() - Int64(bitPattern: t)))) }
        default: break
        }
    }

    private func handleWelcome(_ d: Data, _ off: Int) {
        var r = ByteReader(d, offset: off)
        guard let sid = r.u32(), let w = r.u16(), let h = r.u16(), r.u8() != nil else { return }
        if sid != sessionId { audioSeq.reset(session: sid); audio.flush() }
        sessionId = sid
        gotWelcome = true
        // 오디오 꼬리(19바이트). 없으면 오디오를 모르는 deckd — 소리 옵션은 «맥에서»로 고정.
        audioSupport = AudioSupport(caps: AudioCaps.decode(welcome: d, offset: off))
        audioState = nil
        // WELCOME 을 받을 때마다 원하는 모드를 다시 알린다 — 서버는 HELLO 뒤 3초 안에 확인이 없으면 0 으로 돌아간다.
        if effectiveAudio != .mac { maybeSendAudioMode(force: true) }
        if Int(w) != streamW || Int(h) != streamH {
            streamW = Int(w); streamH = Int(h)
            setStreamSize(streamW, streamH)
            pending.removeAll()
            decoder.reset()
            log("WELCOME — 스트림 \(w)x\(h)")
        }
    }

    private func handleStats(_ d: Data, _ off: Int) {
        var r = ByteReader(d, offset: off)
        guard let sid = r.u32(), let _ = r.u32(), let fps = r.u16(), let enc = r.u16() else { return }
        if sid != sessionId {
            // 서버가 재시작했거나 다른 세션이다 — 처음부터 다시 붙는다
            gotWelcome = false
            audioState = nil
            decoder.release()
            pending.removeAll()
            sendHello()
            return
        }
        lastStats = CACurrentMediaTime()
        srvFps = Int(fps); srvEncMs = Int(enc)
    }

    private func handleAudio(_ d: Data, _ off: Int) {
        guard effectiveAudio != .mac, let p = AudioPacket.decode(d, offset: off) else { return }
        let frames = audioSeq.accept(p)
        guard !frames.isEmpty else { return }
        if lastAudioAt == 0 { audio.start(); log("소리 받기 시작") }
        lastAudioAt = CACurrentMediaTime()
        audioRx += 1; audioRxTotal += 1
        for f in frames { audio.enqueue(silenceBefore: f.silenceBefore, opus: f.frame) }
        if audio.decoderBroken {
            // 맥은 음소거됐는데 기기에서도 소리가 안 나는 상태를 만들지 않는다 → 맥에서 나게 돌려 놓고 화면에 알린다
            audioDecodeFailed = true
            stopAudio()
            log("⚠️ 이 기기에서 맥 소리(Opus)를 풀지 못한다 — 소리를 맥에서 나게 돌려 놓았다")
            maybeSendAudioMode(force: true)
        }
    }

    private func handleVideo(_ d: Data, _ off: Int) {
        var r = ByteReader(d, offset: off)
        guard let fid = r.u32(), let idx16 = r.u16(), let cnt16 = r.u16(), let flags = r.u8(), r.u8() != nil,
              let plen16 = r.u16() else { return }
        let idx = Int(idx16), cnt = Int(cnt16), plen = Int(plen16)
        guard cnt > 0, idx < cnt else { return }
        let start = off + 12
        guard start + plen <= d.count else { return }

        // 이미 지나간 프레임의 늦은 조각은 버린다.
        if fid <= lastCompleted && lastCompleted &- fid < 1000 { return }

        let p: Pending
        if let e = pending[fid] { p = e } else { p = Pending(count: cnt, key: flags & 1 != 0); pending[fid] = p }
        guard idx < p.count else { return }
        if p.parts[idx] == nil {
            p.parts[idx] = d.subdata(in: start..<(start + plen))
            p.have += 1
        }
        // 조각이 빠졌으면 **없는 번호만** 다시 달라고 한다(NACK). 세 번 실패하면 그때만 키프레임.
        let now = Self.nowMs()
        if p.have < p.count && now - p.bornAt > Self.nackAfterMs && now - p.lastNackAt > Self.nackRetryMs {
            if p.nacks < Self.nackMaxTries {
                p.nacks += 1; p.lastNackAt = now
                sendFragNack(fid, p)
            } else if p.key && fid > lastKeyRequestFor && now - lastKeyReqAt > Self.keyReqMinGapMs {
                lastKeyRequestFor = fid; lastKeyReqAt = now
                send(.keyframeRequest, Data())
            }
        }
        if p.have == p.count {
            pending[fid] = nil
            lastCompleted = fid
            var au = [UInt8](); au.reserveCapacity(p.parts.reduce(0) { $0 + ($1?.count ?? 0) })
            for part in p.parts { if let part { au.append(contentsOf: part) } }
            decoder.feed(au, isKeyframe: p.key)
        }
        // 조각이 영영 안 오는 프레임을 걷어낸다.
        if pending.count > 8 {
            let dead = pending.filter { now - $0.value.bornAt > 400 }.map(\.key)
            if !dead.isEmpty {
                lostFrames += dead.count
                dead.forEach { pending[$0] = nil }
                if now - lastKeyReqAt > Self.keyReqMinGapMs { lastKeyReqAt = now; send(.keyframeRequest, Data()) }
            }
        }
    }

    /// 「이 프레임의 이 조각들만 다시」 — frameId(4) count(2) idx(2)×count
    private func sendFragNack(_ fid: UInt32, _ p: Pending) {
        var missing: [UInt16] = []
        for i in 0..<p.count where p.parts[i] == nil {
            missing.append(UInt16(i)); if missing.count >= Proto.nackMax { break }
        }
        guard !missing.isEmpty else { return }
        var b = ByteWriter(); b.u32(fid); b.u16(UInt16(missing.count)); missing.forEach { b.u16($0) }
        send(.fragNack, b.data)
        nackSent += missing.count
    }

    private func statsTick() {
        let rx = rxBytes; rxBytes = 0
        let alive = gotWelcome && (CACurrentMediaTime() - lastStats) < 2.5
        let pps = audioRx; audioRx = 0
        let snap = lastAudioAt > 0 ? audio.snapshot() : nil
        emit(DeckStats(bitrateBps: rx * 8, fps: srvFps, encodeMs: srvEncMs, netMs: netMs,
                       streamW: streamW, streamH: streamH, lostFragments: lostFrames, connected: alive,
                       displays: alive ? displays : [], decodeMs: decoder.latencyMs,
                       note: decoder.lastError ?? "",
                       audioSupport: alive ? audioSupport : .unknown, audioState: alive ? audioState : nil,
                       audioBufMs: snap?.bufferedMs ?? 0, audioTargetMs: snap?.targetMs ?? 0, audioPps: pps,
                       audioDecodeFailed: audioDecodeFailed))
        // QA·진단 로그: 소리를 받는 동안 2초마다 한 줄(콘솔 `AUDIO ` 로 거른다)
        if let s = snap {
            audioLogTick += 1
            if audioLogTick % 2 == 0 {
                let st = audioState.map { "mode=\($0.mode) flags=0x\(String($0.flags, radix: 16)) kbps=\($0.kbps)" } ?? "state=-"
                let line = String(format: "AUDIO pps=%d total=%d dec=%d decErr=%d fill=%d drop(seq)=%d buf=%dms target=%dms underrun=%d jbDrop=%d engine=%@ level=%.1fdBFS %@",
                                  pps, audioRxTotal, s.decoded, s.decodeErrors, s.silenceFilled, audioSeq.dropped,
                                  s.bufferedMs, s.targetMs, s.underruns, s.drops, s.running ? "on" : "off", s.levelDb, st)
                print(line); os_log("%{public}@", line)
            }
        }
        if !alive { gotWelcome = false }   // 끊기면 다음 keepAlive 가 HELLO 를 다시 보낸다
    }

    private func setStreamSize(_ w: Int, _ h: Int) { sizeLock.lock(); _streamSize = (w, h); sizeLock.unlock() }
    private func emit(_ s: DeckStats) { DispatchQueue.main.async { self.onStats?(s) } }
    private func log(_ s: String) { os_log("%{public}@", s); DispatchQueue.main.async { self.onLog?(s) } }

    static let nackAfterMs: Int64 = 80
    static let nackRetryMs: Int64 = 90
    static let nackMaxTries = 3
    static let keyReqMinGapMs: Int64 = 1000
}

/// 맥 선택 목록의 «살아 있나» 표시용 — PING 한 번 보내고 PONG 왕복 ms. 응답이 없으면 nil.
///
/// 🚨 **지금 스트리밍 중인 맥에는 쓰지 않는다**(붙은 맥은 DeckStats.netMs 를 쓴다).
/// 본문은 시각 8바이트만 — 버튼 바이트를 붙이면 deckd 가 그 값으로 버튼을 «대조해 풀어» 버린다.
/// 세션 주인이 아닌 쪽의 PING 에는 deckd 가 9번째 바이트(1 = 다른 기기가 보는 중)를 붙여 준다 → busy.
struct ProbeResult { let ms: Int; let busy: Bool }

func probeDeck(host: String, port: UInt16, token: String, timeoutMs: Int = 900) async -> ProbeResult? {
    guard QAGuard.allows(host) else { return nil }
    return await withCheckedContinuation { cont in
        DispatchQueue.global(qos: .utility).async {
            guard let s = UDPSocket(host: host, port: port, recvBuffer: 64 << 10, timeoutMs: 150) else { cont.resume(returning: nil); return }
            defer { s.close() }
            let tag = Packet.tokenTag(token)
            let t0 = DeckClient.nowMs()
            var b = ByteWriter(); b.u64(UInt64(t0))
            s.send(Packet.frame(.ping, tokenTag: tag, body: b.data))
            let cap = 2048
            let buf = UnsafeMutableRawPointer.allocate(byteCount: cap, alignment: 1)
            defer { buf.deallocate() }
            while DeckClient.nowMs() - t0 < Int64(timeoutMs) {
                let n = s.recv(into: buf, cap: cap)
                if n < 0 { break }
                if n == 0 { continue }
                let d = Data(bytes: buf, count: n)
                if let (t, off) = Packet.parse(d, expectedTag: tag), t == .pong {
                    let busy = d.count > off + 8 && d[d.startIndex + off + 8] == 1
                    cont.resume(returning: ProbeResult(ms: Int(DeckClient.nowMs() - t0), busy: busy)); return
                }
            }
            cont.resume(returning: nil)
        }
    }
}
