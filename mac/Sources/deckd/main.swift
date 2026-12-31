import Foundation
import CoreGraphics
import CoreMedia
import AppKit
import DeckCore

// ─────────────────────────────────────────────────────────────────────────────
// deckd — 폴드8 사이버덱의 맥 쪽 서버
//   화면: ScreenCaptureKit → VideoToolbox H.264 → UDP
//   입력: UDP → CGEvent 주입
// ─────────────────────────────────────────────────────────────────────────────

struct Options {
    /// `--bind` 로 받은 값. nil 이면 [BindAddress.decide] 가 Tailscale 주소(없으면 127.0.0.1)를 고른다.
    var bindExplicit: String? = nil
    /// 실제로 연 주소. 진입점에서 [BindAddress.decide] 결과로 채운다.
    var bind = BindAddress.loopback
    var port: UInt16 = 8790
    var token = ""
    var fps = 30
    var bitrate = 10_000_000
    /// 조각을 내보내는 **순간 속도** 상한(bps). 0 이면 `bitrate × 3`.
    ///
    /// 평균 비트레이트와 별개다. 키프레임은 한 프레임에 150~200KB 가 나오는데,
    /// 그걸 링크가 감당하는 속도보다 빨리 쏟으면 라우터 큐가 넘쳐 **그 프레임만** 통째로 흘린다.
    /// 델타는 작아서 멀쩡히 도착하므로 「연결·수신 정상, 화면만 깨짐」이 된다.
    var burstBps = 0
    /// 합성 프레임 모드 — **화면을 캡처하지 않고** 정해진 크기의 가짜 프레임을 보낸다.
    ///
    /// 송신 경로(조각화·페이싱·재전송 링·NACK)를 **TCC 권한 없이** 끝단으로 시험하기 위한 이음매다.
    /// 화면 기록 권한은 바이너리 해시에 묶여서, 새로 빌드한 바이너리는 재승인 전까지 캡처를 못 한다
    /// — 그 사이에도 프로토콜은 시험할 수 있어야 한다. 0 이면 끈다(운영 기본값).
    var syntheticKB = 0
    /// 합성 모드의 델타 프레임 크기(KB). 기본 2. 키우면 페이싱이 걸려 송신 대기열이 밀린다(e2e 시험용).
    var syntheticDeltaKB = 2
    /// 합성 모드에서 세션 시작 뒤 이 시각(초)에 키프레임 두 배 크기의 델타 6장을 연달아 낸다(장면 전환 흉내).
    /// 0 이면 끈다. e2e 가 «서버 스스로 버리고 키프레임을 다시 요청하는가»를 보려고 둔다.
    var syntheticSpikeAt = 0.0
    /// 시험 모드 — 환경변수 `DECKD_TEST_MODE=1` 로만 켠다(README «시험 모드와 e2e»).
    /// 화면 캡처·맥 음소거·입력 주입·손쉬운 사용 권한 요청을 하지 않고, 127.0.0.1 에만 연다.
    var testMode = false
    var displayID: CGDirectDisplayID? = nil
    var listDisplays = false
    /// 프로토콜 골든 바이트열을 찍고 끝낸다 — 폰 쪽 Protocol.kt 와 대조용(`run.sh golden`).
    var printGolden = false
    /// INPUT 배치(hex)를 풀어 한 줄로 찍고 끝낸다 — 폰 쪽 인코더와 대조용(`run.sh golden`).
    var decodeInputHex: String? = nil
    /// 입력을 **주입하지 않고** 절대좌표 환산 결과만 로그로 남긴다(검증용).
    /// 사용자가 쓰는 맥에 커서를 쏘지 않고 좌표 수학을 재려고 둔 이음매다 — `--synthetic` 과 같은 발상.
    var dryInput = false
    var showsCursor = true
    var maxWidth = 2048
    var autoResize = false
    /// 활성 디스플레이가 0개일 때(덮개 닫힘·모니터 없음) 가상 화면을 만들어 그걸 캡처한다.
    /// 화면이 하나라도 있으면 아무것도 하지 않는다. 상시 서버로 쓰는 맥(덮개를 닫아 두는 맥)에 준다.
    var headlessDisplay = false
    var deckPoints = 840
    var verbose = false
    /// 소리 송출을 아예 끈다(WELCOME 의 audioCaps = 0). 클라가 모드 1·2 를 골라도 0 으로 남는다.
    var noAudio = false
    /// Opus 목표 비트레이트(kbps). 스테레오 64~96 이 음악까지 무난하다.
    var audioKbps = 96
    /// 오디오 골든(`이름=hex` 줄)을 찍고 끝낸다 — `run.sh golden` 이 폰 쪽과 대조.
    var printAudioGolden = false
    /// 송신 대기열이 이 시간(ms)을 넘으면 영상을 버리고 키프레임을 요청한다([SendPolicy]).
    var videoBacklogMs = 300.0
    /// 송신 대기열이 이 시간(ms)을 넘으면 소리 패킷을 버린다.
    var audioBacklogMs = 200.0
    var selfTest = false
}

func parseArgs() -> Options {
    var o = Options()
    var it = CommandLine.arguments.dropFirst().makeIterator()
    while let a = it.next() {
        switch a {
        case "--bind":      o.bindExplicit = it.next()
        case "--port":      o.port = UInt16(it.next() ?? "") ?? o.port
        case "--selftest":  o.selfTest = true
        case "--token":     o.token = it.next() ?? ""
        case "--fps":       o.fps = Int(it.next() ?? "") ?? o.fps
        case "--bitrate":   o.bitrate = Int(it.next() ?? "") ?? o.bitrate
        case "--burst-mbps": o.burstBps = Int((Double(it.next() ?? "0") ?? 0) * 1_000_000)
        case "--synthetic": o.syntheticKB = Int(it.next() ?? "0") ?? 0
        case "--synthetic-delta": o.syntheticDeltaKB = max(1, Int(it.next() ?? "") ?? o.syntheticDeltaKB)
        case "--synthetic-spike": o.syntheticSpikeAt = max(0, Double(it.next() ?? "") ?? 0)
        case "--display":   o.displayID = UInt32(it.next() ?? "")
        case "--max-width": o.maxWidth = Int(it.next() ?? "") ?? o.maxWidth
        case "--list-displays": o.listDisplays = true
        case "--print-protocol-golden": o.printGolden = true
        case "--decode-input": o.decodeInputHex = it.next() ?? ""
        case "--dry-input": o.dryInput = true
        case "--no-cursor": o.showsCursor = false
        case "--autoresize": o.autoResize = true
        case "--headless-display": o.headlessDisplay = true
        case "--deck-points": o.deckPoints = Int(it.next() ?? "") ?? o.deckPoints
        case "--no-audio": o.noAudio = true
        case "--audio-kbps": o.audioKbps = max(16, min(256, Int(it.next() ?? "") ?? o.audioKbps))
        case "--print-audio-golden": o.printAudioGolden = true
        case "--video-backlog-ms": o.videoBacklogMs = max(30, Double(it.next() ?? "") ?? o.videoBacklogMs)
        case "--audio-backlog-ms": o.audioBacklogMs = max(20, Double(it.next() ?? "") ?? o.audioBacklogMs)
        case "-v", "--verbose": o.verbose = true
        case "-h", "--help":
            print("""
            deckd — 폴드8 사이버덱 맥 서버

            사용법: deckd [옵션]
              --bind <ip>        바인딩 주소 (기본: utun 인터페이스의 Tailscale 주소 100.64.0.0/10, 없으면 127.0.0.1)
                                 0.0.0.0 을 주면 모든 인터페이스에서 받는다 — 경고를 찍는다
              --port <n>         UDP 포트 (기본 8790)
              --token <str>      공유 토큰. 없으면 ~/.config/deckd/token 을 읽고, 그것도 없으면 생성한다
              --fps <n>          목표 프레임레이트 (기본 30)
              --bitrate <bps>    목표 비트레이트 (기본 10000000)
              --burst-mbps <n>   조각 송신의 «순간 속도» 상한 (기본: 비트레이트의 3배)
                                 같은 랜이면 신경 쓸 필요 없다. 인터넷 너머(다른 망)로 보낼 때
                                 이 값이 업링크보다 크면 키프레임이 통째로 유실된다 — 낮춰라
              --display <id>     처음 캡처할 디스플레이 ID (기본: 주 화면). 폰에서 바꿀 수 있다
              --max-width <px>   스트림 가로 상한 (기본 2048)
              --autoresize       대상 디스플레이를 폰 비율 + 작은 포인트의 HiDPI 모드로 바꾼다
                                 (가상 디스플레이 전용. 맥 본 화면에 쓰면 그 화면도 같이 바뀐다)
              --headless-display 켜진 화면이 하나도 없을 때(덮개 닫힘·모니터 없음)만 1512x982pt 가상 화면을
                                 만들어 캡처한다. 세션이 끝나면 걷는다. 실제 화면이 있으면 아무것도 안 한다
              --deck-points <n>  --autoresize 가 노릴 «포인트 가로폭». 작을수록 폰에서 글자가 크다
                                 (기본 840 — DeskPad 에서 실제로 쓸 수 있는 16:10 HiDPI 중 최소. 폰 글자가
                                 14" 맥북에서 보던 것과 거의 같은 물리 크기가 된다)
              --synthetic <KB>   화면을 캡처하지 않고 그 크기의 «가짜 키프레임»을 보낸다(시험용).
                                 조각화·페이싱·NACK 재전송을 TCC 권한 없이 검증한다
              --synthetic-delta <KB>  합성 모드의 델타 프레임 크기 (기본 2)
              --synthetic-spike <초>  합성 모드에서 그 시각에 키프레임 두 배 크기 델타 6장을 연달아 낸다(장면 전환 흉내)
              --no-cursor        맥 마우스 커서를 화면에 그리지 않는다
              --list-displays    디스플레이 목록만 출력하고 종료
              --print-protocol-golden  DISPLAYS 패킷 골든 바이트열(hex)을 출력하고 종료
              --decode-input <hex>     INPUT 배치 본문(hex)을 풀어 한 줄로 출력하고 종료
              --dry-input        입력을 주입하지 않고 절대좌표 환산만 로그로 남긴다(검증용)
              --no-audio         소리 송출을 끈다(클라의 «이 기기로/둘 다» 요청을 받지 않는다)
              --audio-kbps <n>   Opus 목표 비트레이트 (기본 96)
              --print-audio-golden  오디오 패킷 골든(이름=hex)을 출력하고 종료
              --video-backlog-ms <n>  송신 대기열이 이 시간을 넘으면 영상을 버리고 키프레임 요청 (기본 300.
                                      키프레임 송신 예상 시간 × 1.5 가 더 크면 그 값)
              --audio-backlog-ms <n>  송신 대기열이 이 시간을 넘으면 소리 패킷을 버린다 (기본 200)
              -v, --verbose      프레임 단위 로그

            시험 모드: 환경변수 DECKD_TEST_MODE=1
              화면 캡처·맥 음소거·입력 주입·손쉬운 사용 권한 요청을 하지 않는다. 합성 프레임만 보낸다.
              127.0.0.1 에만 열고(--bind 는 127.x 만 받는다), --token 이 꼭 있어야 한다.
              키프레임은 첫 프레임과 요청받을 때만 낸다. e2e 는 mac/scripts/e2e.sh
            """)
            exit(0)
        default:
            FileHandle.standardError.write("알 수 없는 인자: \(a)\n".data(using: .utf8)!)
            exit(2)
        }
    }
    if ProcessInfo.processInfo.environment["DECKD_TEST_MODE"] == "1" {
        o.testMode = true
        if o.syntheticKB <= 0 { o.syntheticKB = 64 }
    }
    return o
}

func loadOrCreateToken(_ given: String) -> String {
    if !given.isEmpty { return given }
    let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/deckd")
    let file = dir.appendingPathComponent("token")
    if let s = try? String(contentsOf: file, encoding: .utf8) {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { return t }
    }
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let t = (0..<32).map { _ in "0123456789abcdef".randomElement()! }.reduce(into: "") { $0.append($1) }
    try? t.write(to: file, atomically: true, encoding: .utf8)
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    print("🔑 토큰을 새로 만들어 저장했다: \(file.path)")
    return t
}

/// 지금 켜져 있는 디스플레이 id 들(정렬). 꽂고 뽑기 감지용 — 동기이고 싸다.
func activeDisplayIDs() -> [CGDirectDisplayID] {
    var n: UInt32 = 0
    guard CGGetActiveDisplayList(0, nil, &n) == .success, n > 0 else { return [] }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(n))
    guard CGGetActiveDisplayList(n, &ids, &n) == .success else { return [] }
    return Array(ids.prefix(Int(n))).sorted()
}

func log(_ s: String) {
    let ts = DateFormatter()
    ts.dateFormat = "HH:mm:ss"
    print("[\(ts.string(from: Date()))] \(s)")
    fflush(stdout)
}

// MARK: - 서버 본체

final class DeckServer {
    let opts: Options
    let tag: Data
    let udp: UDPServer
    let capture = ScreenCapture()
    let encoder: VideoEncoder
    /// 지금 세션 주인이 HELLO 로 알린 능력. 옛 클라면 전부 꺼짐 = 예전과 같은 동작.
    private var caps = ViewerCaps()
    private let rateLock = NSLock()
    private var rate: RateController
    private let cursorWatcher = CursorWatcher()
    private var cursorTimer: Timer?
    /// 커서를 영상에 그릴까. 클라가 직접 그리면 뺀다.
    private var drawCursor: Bool { opts.showsCursor && !cursorReady }
    private var cursorReady = false
    /// 지금 스트림에 «실제로 적용된» 능력·뷰포트. 시작하는 사이에 다른 클라가 HELLO 하면 caps 와 달라진다.
    private var appliedCaps = ViewerCaps()
    private var appliedViewport = CGSize.zero
    private let startGate = NSLock()
    private var starting = false, startAgain = false, startAgainForce = false
    /// WELCOME 을 보낸 뒤에만 영상을 낸다. 그 전 프레임은 held 로 들고 있는다.
    private var ready = false
    /// 마지막으로 인코딩한 화면. 화면이 멈춰 있으면 새 프레임이 안 오므로, 키프레임 요청이 오면 이것을 다시 인코딩한다.
    private var lastShown: (CVPixelBuffer, CMTime)?
    /// 밀려서 건너뛴 마지막 프레임. 화면이 그대로 멈추면 이게 «최종 모습»이라 반드시 나중에 보낸다.
    private var held: (CVPixelBuffer, CMTime)?
    private let heldLock = NSLock()
    private var heldTimer: DispatchSourceTimer?
    private var gestureTimer: DispatchSourceTimer?
    private var lastAccepted = CFAbsoluteTimeGetCurrent()
    private var skipped = 0
    /// 입력 큐에서만 쓴다(만들고 없애는 것도 그 큐에서).
    var injector: InputInjector?
    /// 입력은 받은 순서대로 여기서만 주입한다. 수신 스레드에서 하면 포커스 조회·언어 전환 동안 PING·재전송이 멈춘다.
    private let inputQueue = DispatchQueue(label: "deck.input", qos: .userInteractive)
    private let inputTarget = InputTarget()
    private var reliable = ReliableInput()      // 수신 스레드에서만
    /// 주입할 준비가 됐나. 아니면 INPUT_R 을 받지도 확인하지도 않는다 — 클라가 들고 있다가 다시 보낸다.
    private var inputReady: Bool { readyLock.lock(); defer { readyLock.unlock() }; return _inputReady }
    private var _inputReady = false
    private let readyLock = NSLock()
    private func setInputReady(_ on: Bool) { readyLock.lock(); _inputReady = on; readyLock.unlock() }
    /// 이번 접속이 INPUT_R 을 쓴다 — 떼기도 재전송되므로 PING 버튼 대조를 하지 않는다.
    private var peerReliable = false

    private var frameId: UInt32 = 0
    private var streamSize = CGSize(width: 1280, height: 800)
    private var clientViewport = CGSize(width: 1080, height: 1080)
    private var streaming = false
    /// 폰이 보고 있는 «화면 안의 사각형»(디스플레이 로컬 포인트). 전체 = 디스플레이 크기.
    private var cropRect: CGRect = .zero
    private var lastViewApply: Date = .distantPast
    private var sessionId: UInt32 = 0
    /// 폰이 고른 디스플레이. nil 이면 [pickDisplay] 의 기본(CLI `--display` → 주 화면).
    /// 🚨 이 값은 **캡처 대상**만 정한다. 모드 변경(`fitDisplay`)에는 절대 쓰지 않는다.
    private var selectedDisplay: CGDirectDisplayID?
    /// --headless-display 로 만든 가상 화면. 세션 동안만 쥔다.
    private var headless: HeadlessDisplay?
    /// 마지막으로 조회한 디스플레이 목록 — DISPLAYS 재전송용(UDP 라 한 번 보낸 것이 유실될 수 있다).
    private var lastDisplays: [ScreenCapture.DisplayInfo] = []
    /// 꽂고 뽑기 감지용. `CGGetActiveDisplayList` 는 동기·저렴해서 1초마다 봐도 된다.
    private var lastActiveIDs: [CGDirectDisplayID] = []
    private var statsTicks = 0
    /// 스트리밍 시작이 실패했을 때(대개 TCC 거부) 재시도를 눌러 둔다.
    /// 클라는 WELCOME 을 못 받으면 매초 HELLO 를 다시 보내므로, 막아두지 않으면 실패가 초당 돈다.
    private var lastStartAttempt: Date = .distantPast
    /// 폰에서 마지막으로 패킷을 받은 때. 폰은 1초마다 PING 을 보낸다.
    /// 🚨 BYE 없이 사라지는 경우(절전·망 끊김)가 흔하다 — 이걸로 끊김을 판정해 캡처를 내린다.
    private var lastHeard: Date = .distantPast
    private let idleTimeout: TimeInterval = 10

    /// 최근 프레임의 조각 패킷을 들고 있는다 — NACK 이 오면 **그 번호만** 다시 보낸다.
    ///
    /// 🚨 **개수가 아니라 시간으로 잡는다.** 처음에 «4개»로 뒀다가 곧바로 틀린 걸 알았다 —
    ///    30fps 면 4개는 **133ms** 인데, NACK 은 탐지 80ms + 편도 지연 뒤에 오고 재시도까지 하면
    ///    400ms 가 넘는다. 그러면 NACK 이 거의 다 「이미 버린 프레임」으로 떨어져 아무 효과가 없다.
    ///    클라가 미완성 프레임을 400ms 에 버리므로 그보다 넉넉한 600ms 를 들고 있는다.
    /// 🚨 sendQueue 에서만 읽고 쓴다. 대기열에서 버린 프레임은 보내지 않았으므로 여기 들어오지 않는다 —
    ///    그 번호로 NACK 이 올 일은 없다(frameId 도 실제로 보낼 때 매긴다).
    private var recentFrames: [(fid: UInt32, packets: [Data], at: Date, bytes: Int)] = []
    private let recentFramesTTL: TimeInterval = 0.6
    /// recentFrames·sendingFid·sentUpTo 를 지킨다(인코더 콜백이 쓰고 수신 스레드가 읽는다).
    private let framesLock = NSLock()
    /// 지금 내보내는 중인 프레임과, 어디까지 보냈나. 아직 안 보낸 조각의 NACK 은 유실이 아니다.
    private var sendingFid: UInt32 = 0, sentUpTo = Int.max
    /// 총량 상한. 키프레임이 연달아 나오는 구간에서 메모리가 부는 것을 막는다.
    private let recentFramesMaxBytes = 4 << 20

    /// 조각 12개를 내보낸 뒤 쉴 시간(µs). **버스트 상한에서 유도한다.**
    /// 전에는 200µs 상수였는데 그게 ≈576Mbps 라 사실상 제한이 없었다.
    private var paceUSec: UInt32 {
        return UInt32(max(0, min(50_000,
            Double(12 * Proto.maxDatagram * 8) / Double(max(1, burstBps)) * 1_000_000)))
    }
    /// 버스트 상한. 비트레이트를 자동으로 내렸으면 그만큼 같이 내린다(8Mbps 아래로는 안 내린다).
    private var burstBps: Int { opts.burstBps > 0 ? opts.burstBps : min(opts.bitrate * 3, max(currentBitrate * 3, 8_000_000)) }

    // MARK: 송신 대기열 (README «송신 대기열 제한»)
    //
    // 영상 조각과 NACK 재전송은 전용 직렬 큐 [sendQueue] 에서 페이싱하며 보낸다. 인코더 콜백 스레드는
    // 대기열에 넣고 바로 돌아온다. 넣기 전에 [SendPolicy] 가 대기 시간을 보고 받을지 정한다.
    // 🚨 recentFrames·frameId 는 sendQueue 에서만 만진다(전에는 인코더 스레드와 수신 스레드가 같이 만졌다).
    private let sendQueue = DispatchQueue(label: "deck.send", qos: .userInteractive)
    /// 아래 «sendLock» 표시 필드를 지킨다. 인코더·오디오·수신 스레드와 sendQueue 가 같이 본다.
    private let sendLock = NSLock()
    private var policy: SendPolicy                       // sendLock
    /// 아직 sendto 로 넘기지 못한 바이트(시작 전 작업 + 진행 중 작업의 남은 몫). sendLock
    private var queuedBytes = 0
    /// 아직 시작하지 않은 작업(id, 넣은 시각 초). 직렬 큐라 FIFO 다. sendLock
    private var waiting: [(id: UInt64, at: Double)] = []
    private var jobSeq: UInt64 = 0                       // sendLock
    /// 올리면 대기 중인 작업(영상·재전송)이 시작할 때 전부 건너뛴다. sendLock
    private var sendGen: UInt64 = 0
    private var droppedFrames = 0                        // sendLock
    private var droppedAudio = 0                         // sendLock
    private var skippedNacks = 0                         // sendLock
    private var lastDropLog: Double = 0                  // sendLock
    /// 합성 모드에서 키프레임 요청을 받았나(합성 송출은 인코더를 거치지 않는다). sendLock
    private var syntheticKeyPending = false
    /// 대기열에 들어갔지만 아직 다 보내지 못한 키프레임 수. 0 보다 크면 소리 기준을 완화한다.
    /// 넣을 때 +1, sendQueue 작업이 끝날 때 -1(세대와 상관없이). sendLock
    private var keyframesInFlight = 0

    private static func nowSec() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    /// 아직 시작하지 않은 송신 작업 수. 밀리면 인코딩 전에 건너뛰려고 본다([offerLocked]).
    private var pendingSendJobs: Int { sendLock.lock(); defer { sendLock.unlock() }; return waiting.count }

    /// sendLock 을 쥔 채로 부른다.
    private func backlogLocked(_ now: Double) -> Double {
        let oldest = waiting.first.map { (now - $0.at) * 1000 } ?? 0
        return SendPolicy.backlogMs(queuedBytes: queuedBytes, drainBps: burstBps, oldestWaitMs: oldest)
    }

    /// sendLock 을 쥔 채로 부른다. 작업 하나를 대기열에 올리고 (id, 세대)를 돌려준다.
    private func enqueueLocked(bytes: Int, now: Double) -> (UInt64, UInt64) {
        jobSeq &+= 1
        waiting.append((id: jobSeq, at: now))
        queuedBytes += bytes
        return (jobSeq, sendGen)
    }

    /// sendQueue 에서 작업이 시작될 때. 그 사이 대기열이 비워졌으면 false(그 작업은 건너뛴다).
    private func beginJob(id: UInt64, gen: UInt64, bytes: Int) -> Bool {
        sendLock.lock(); defer { sendLock.unlock() }
        if let i = waiting.firstIndex(where: { $0.id == id }) { waiting.remove(at: i) }
        if gen != sendGen { queuedBytes = max(0, queuedBytes - bytes); return false }
        return true
    }

    /// 키프레임 작업 하나가 끝났을 때(보냈거나 건너뛰었을 때). 넣을 때 +1 한 것을 여기서 꼭 -1 한다 —
    /// 세대가 바뀌어 건너뛴 작업도 sendQueue 에서 이 블록은 돈다.
    private func keyframeLeft() {
        sendLock.lock(); keyframesInFlight = max(0, keyframesInFlight - 1); sendLock.unlock()
    }

    /// 보낸 만큼 대기 바이트를 줄인다.
    private func consumed(_ n: Int) {
        sendLock.lock(); queuedBytes = max(0, queuedBytes - n); sendLock.unlock()
    }

    /// 세션이 바뀔 때 대기열과 판단 상태를 처음으로 돌린다.
    private func resetSendQueue() {
        sendLock.lock()
        sendGen &+= 1
        policy = SendPolicy(videoLimitMs: opts.videoBacklogMs, audioLimitMs: opts.audioBacklogMs, drainBps: burstBps)
        syntheticKeyPending = false
        sendLock.unlock()
    }

    /// 인코더(합성 모드면 합성 송출)에 키프레임을 요청한다.
    private func requestKeyframe() {
        encoder.requestKeyframe()
        sendLock.lock(); syntheticKeyPending = true; sendLock.unlock()
    }

    private var currentBitrate: Int { rateLock.lock(); defer { rateLock.unlock() }; return rate.target }

    // MARK: 오디오 상태 (README «오디오»)
    /// 지금 적용된 소리 모드. 세션(스트리밍)이 끝나면 늘 .mac 으로 돌아간다.
    private var audioMode: AudioMode = .mac
    /// HELLO 를 새로 받은 뒤 이 시각까지 AUDIO_MODE 로 다시 확인받지 못하면 .mac 으로 돌린다.
    /// 같은 기기가 재접속하면(접기/펴기) 곧바로 AUDIO_MODE 를 다시 보내므로 맥 소리가 깜빡이지 않고,
    /// 오디오를 모르는 다른 기기가 세션을 가져가면 3초 안에 원래대로 돌아간다.
    private var audioLeaseUntil: Date?
    private var audioSeq: UInt32 = 0
    private var audioFailed = false
    private let opus: OpusEncoder?
    private let opusLock = NSLock()
    let muter: MacOutputMuter
    private var audioPackets = 0
    private var audioBytes = 0
    private var syntheticAudioTimer: DispatchSourceTimer?

    // 텔레메트리
    private var sentBytes = 0
    /// NACK 으로 다시 보낸 조각 수(텔레메트리·진단용)
    private var resentFragments = 0
    private var sentFrames = 0
    private var lastEncodeMs: Double = 0
    private var statsTimer: DispatchSourceTimer?

    init(opts: Options, token: String) throws {
        self.opts = opts
        self.tag = Packet.tokenTag(token)
        self.udp = try UDPServer(bindHost: opts.bind, port: opts.port)
        self.encoder = VideoEncoder(bitrate: opts.bitrate)
        self.rate = RateController(ceiling: opts.bitrate)
        self.policy = SendPolicy(videoLimitMs: opts.videoBacklogMs, audioLimitMs: opts.audioBacklogMs, drainBps: opts.burstBps > 0 ? opts.burstBps : opts.bitrate * 3)
        self.opus = opts.noAudio ? nil : OpusEncoder(kbps: opts.audioKbps)
        // 시험 모드에서는 가짜 음소거기다 — 상태만 바꾸고 로그를 남긴다(CoreAudio·복원 파일을 건드리지 않는다).
        self.muter = MacOutputMuter(port: opts.port, dryRun: opts.testMode)
        muter.log = { log($0) }
        // 🚨 지난번 프로세스가 맥을 음소거해 둔 채 죽었으면(크래시·SIGKILL) 여기서 되돌린다.
        if !opts.testMode { muter.recoverFromFile() }
        if !opts.noAudio && opus == nil { log("⚠️ Opus 인코더를 만들지 못했다 — 소리 송출 불가") }
    }

    func run() {
        udp.onPacket = { [weak self] type, data, off, from in self?.route(type, data, off, from) }
        udp.start(expectedTag: tag)

        encoder.onEncoded = { [weak self] annexB, isKey, ms in
            self?.sendVideo(annexB, isKeyframe: isKey, encodeMs: ms)
        }

        capture.onFrame = { [weak self] pb, pts in
            guard let self, self.udp.hasPeer else { return }
            self.offer(pb, pts)
        }
        capture.onStopped = { reason in
            log("⚠️ 캡처가 멈췄다: \(reason)")
        }
        capture.onAudio = { [weak self] sb in
            guard let self, self.audioMode != .mac else { return }
            self.opusLock.lock(); self.opus?.append(sb); self.opusLock.unlock()
        }
        opus?.onPacket = { [weak self] pkt, ts in self?.sendAudio(pkt, timestamp: ts) }

        startStatsTimer()
        startHeldTimer()
        startCursorTimer()
        if opts.testMode {
            log("🧪 시험 모드(DECKD_TEST_MODE=1) — 화면 캡처·맥 음소거·입력 주입 없음, 합성 프레임 키 \(opts.syntheticKB)KB · 델타 \(opts.syntheticDeltaKB)KB")
        } else {
            inputTarget.startWatchingKeyTarget()
        }
        log("🎛  deckd 대기 중 — \(opts.bind):\(opts.port) (UDP)")
    }

    /// 프레임을 인코더에 넣거나, 밀려 있으면 마지막 하나만 들고 기다린다.
    private func offer(_ pb: CVPixelBuffer, _ pts: CMTime) {
        rateLock.lock(); let congested = rate.congested; rateLock.unlock()
        heldLock.lock(); defer { heldLock.unlock() }
        offerLocked(pb, pts, congested)
    }
    /// heldLock 을 쥔 채로. 보류 프레임을 꺼내 넣는 쪽도 같은 락 안이라야 «옛 프레임이 새 프레임 뒤에» 나가지 않는다.
    private func offerLocked(_ pb: CVPixelBuffer, _ pts: CMTime, _ congested: Bool) {
        let now = CFAbsoluteTimeGetCurrent()
        // 밀리지 않을 때: 인코더 대기 3장까지. 네트워크가 크게 밀렸을 때: 초당 약 8장으로 줄인다.
        // 인코딩을 마친 프레임은 송신 대기열에서 기다리므로, 인코더 안과 대기열을 합쳐서 센다.
        if !ready || encoder.backlog + pendingSendJobs >= 3 || (congested && now - lastAccepted < 0.125) {
            if held != nil { skipped += 1 }
            held = (pb, pts)
            return
        }
        held = nil
        lastShown = (pb, pts)
        lastAccepted = now
        encoder.encode(pb, pts: pts)
    }

    private func startHeldTimer() {
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "deck.held"))
        t.schedule(deadline: .now() + 0.02, repeating: 0.02)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            self.rateLock.lock(); let congested = self.rate.congested; self.rateLock.unlock()
            self.heldLock.lock(); defer { self.heldLock.unlock() }
            guard self.streaming, self.ready else { return }
            if let h = self.held { self.offerLocked(h.0, h.1, congested) }
            else if self.encoder.wantsKeyframe, CFAbsoluteTimeGetCurrent() - self.lastAccepted > 0.1, let l = self.lastShown {
                // 화면이 멈춰 있다 — 마지막 화면을 1ms 뒤 시각으로 다시 인코딩한다(시각은 늘 늘어나야 한다)
                self.offerLocked(l.0, CMTimeAdd(l.1, CMTime(value: 1, timescale: 1000)), congested)
            }
        }
        t.resume(); heldTimer = t
        let g = DispatchSource.makeTimerSource(queue: inputQueue)
        g.schedule(deadline: .now() + 0.1, repeating: 0.1)
        g.setEventHandler { [weak self] in self?.injector?.gestureTick() }
        g.resume(); gestureTimer = g
    }

    /// 커서 모양을 30Hz 로 보고 바뀌면 보낸다. UDP 유실 대비로 2초마다 지금 모양을 다시 보낸다.
    private func startCursorTimer() {
        var tick = 0
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            guard let self, self.streaming, self.caps.cursor else { return }
            tick += 1
            let changed = self.cursorWatcher.poll()
            if changed || tick % 60 == 0 { self.sendCursor() }
        }
        RunLoop.main.add(t, forMode: .common)
        cursorTimer = t
    }
    private func sendCursor() {
        guard udp.hasPeer else { return }
        for b in cursorWatcher.bodies { udp.send(Packet.frame(.cursor, tokenTag: tag, body: b)) }
    }

    private func startStatsTimer() {
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "deck.stats"))
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            let bps = self.sentBytes * 8
            let fps = self.sentFrames
            self.sentBytes = 0
            self.sentFrames = 0
            if self.streaming, Date().timeIntervalSince(self.lastHeard) > self.idleTimeout {
                Task { await self.stopStreaming("폰에서 \(Int(self.idleTimeout))초간 응답 없음") }
                return
            }
            // 🚨 세션이 없을 때 STATS 를 보내면 안 된다. 클라가 «수신 중»으로 오판해
            //    HELLO 를 다시 안 보내고, 서버 재시작 때마다 영구 교착이 된다(2026-09-22 실측).
            guard self.udp.hasPeer, self.streaming else { return }
            var w = ByteWriter()
            w.u32(self.sessionId)
            w.u32(UInt32(min(bps, Int(UInt32.max))))
            w.u16(UInt16(min(fps, 65535)))
            w.u16(UInt16(min(Int(self.lastEncodeMs), 65535)))
            w.u16(UInt16(Int(self.streamSize.width)))
            w.u16(UInt16(Int(self.streamSize.height)))
            self.udp.send(Packet.frame(.stats, tokenTag: self.tag, body: w.data))
            self.statsTicks += 1
            // 시험 모드는 디스플레이를 보지 않는다(목록 조회가 화면 기록 권한 창을 띄울 수 있다).
            let ids = self.opts.testMode ? [] : activeDisplayIDs()
            if ids != self.lastActiveIDs {
                let first = self.lastActiveIDs.isEmpty
                self.lastActiveIDs = ids
                if !first { Task { await self.displaysChanged() } }
            } else if self.statsTicks % 5 == 0 {
                self.sendDisplays()
            }
            if self.statsTicks % 5 == 0 { self.sendAudioState() }
            if let until = self.audioLeaseUntil, Date() > until {
                self.audioLeaseUntil = nil
                Task { await self.setAudioMode(.mac, why: "새 HELLO 뒤 3초간 AUDIO_MODE 확인 없음") }
            }
            if self.opts.verbose, self.audioMode != .mac {
                log("🔊 소리 \(self.audioPackets)패킷/s \(String(format: "%.0f", Double(self.audioBytes * 8) / 1000))kbps 모드 \(self.audioMode.rawValue)")
            }
            self.audioPackets = 0; self.audioBytes = 0
            if self.opts.verbose {
                self.sendLock.lock()
                let q = self.backlogLocked(Self.nowSec())
                let drops = "버림 영상 \(self.droppedFrames) 소리 \(self.droppedAudio) 재전송생략 \(self.skippedNacks)"
                self.droppedFrames = 0; self.droppedAudio = 0; self.skippedNacks = 0
                self.sendLock.unlock()
                log("↑ \(String(format: "%.2f", Double(bps)/1_000_000))Mbps \(fps)fps enc \(String(format: "%.1f", self.lastEncodeMs))ms \(Int(self.streamSize.width))x\(Int(self.streamSize.height)) 대기 \(Int(q))ms \(drops)")
            }
        }
        t.resume()
        statsTimer = t
    }

    // MARK: 수신 라우팅

    /// 세션 주인(마지막 HELLO 를 보낸 쪽)만 조작·영상 요청을 할 수 있다.
    /// 다른 쪽은 PING 에 답(PONG)만 받는다 — 그래야 «서버는 살아 있는데 영상이 안 온다 = 다른 기기가 보는 중»을 안다.
    private func route(_ type: PacketType, _ data: Data, _ off: Int, _ from: sockaddr_in) {
        if type == .displaysQuery {
            // 시험 모드는 디스플레이를 보지 않는다(목록 조회가 화면 기록 권한 창을 띄울 수 있다).
            if opts.testMode { return }
            Task {
                guard let list = try? await ScreenCapture.listDisplays() else { return }
                self.udp.send(Packet.frame(.displays, tokenTag: self.tag, body: DisplayList.encode(self.displayEntries(list))), to: from)
            }
            return
        }
        if type == .hello {
            if udp.adopt(from) {
                reliable.forget(); peerReliable = false
                inputQueue.async { [self] in injector?.releaseOwnButton(); injector?.releaseHeldModifiers(); injector?.cancelGestures() }
            }
        } else if !udp.touchIfPeer(from) {
            if type == .ping, let t = ByteReader(data, offset: off).u64Peek() {
                // 9번째 바이트 = 지금 다른 주인이 보고 있나(1) / 아무도 없나(0). 폰은 앞 8바이트만 읽는다.
                var w = ByteWriter(); w.u64(t); w.u8(udp.hasPeer && streaming ? 1 : 0)
                udp.send(Packet.frame(.pong, tokenTag: tag, body: w.data), to: from)
            }
            return
        }
        handle(type, data, off)
    }

    private func handle(_ type: PacketType, _ data: Data, _ off: Int) {
        lastHeard = Date()
        // 시험 모드: 화면 크기·영역·대상을 바꾸는 요청은 캡처·디스플레이 API 를 부르므로 받지 않는다.
        if opts.testMode, type == .resize || type == .view || type == .selectDisplay {
            log("🧪 \(type) 무시(시험 모드 — 디스플레이를 건드리지 않는다)")
            return
        }
        switch type {
        case .hello:
            var r = ByteReader(data, offset: off)
            guard let vw = r.u16(), let vh = r.u16() else { return }
            // 소리 모드는 «다시 확인받을 때까지» 3초만 유지한다(audioLeaseUntil 주석).
            if audioMode != .mac { audioLeaseUntil = Date().addingTimeInterval(3) }
            _ = r.u16() // dpi (현재 미사용)
            let vp = CGSize(width: Int(vw), height: Int(vh))
            let newCaps = ViewerCaps.decode(&r)
            let sameCaps = newCaps == caps && newCaps == appliedCaps
            caps = newCaps
            if !sameCaps { resetRate() }
            let capsChanged = streaming && newCaps != appliedCaps
            // HELLO 는 재전송된다(클라의 keepAlive 가 WELCOME 을 못 받으면 계속 보낸다).
            // 같은 뷰포트로 이미 스트리밍 중이면 WELCOME 만 다시 주고 캡처는 건드리지 않는다.
            if streaming, vp == clientViewport, sameCaps {
                sendWelcome()
                sendDisplays()
                requestKeyframe()
                return
            }
            clientViewport = vp
            inputQueue.async { [self] in
                injector?.releaseOwnButton()   // 우리가 누른 채 남은 버튼만 놓는다
                injector?.releaseHeldModifiers()
            injector?.cancelGestures()
            }
            log("👋 접속: \(udp.peerDescription) 뷰포트 \(vw)x\(vh)")
            if opts.syntheticKB > 0 { startSynthetic(); return }
            // 다른 종류의 클라가 이어받으면 코덱·커서 방식이 달라지므로 재시도 억제에 걸리지 않고 바로 다시 건다.
            Task { await self.startStreaming(force: capsChanged) }

        case .report:
            guard caps.report else { return }
            var r = ByteReader(data, offset: off)
            guard let q = r.u16(), let l = r.u16() else { return }
            rateLock.lock()
            let was = rate.target
            let to = rate.report(queueMs: Int(q), lostPermille: Int(l), now: CFAbsoluteTimeGetCurrent())
            rateLock.unlock()
            if let to {
                encoder.setBitrate(to)
                if to < was || to == opts.bitrate {
                    log("📶 비트레이트 \(String(format: "%.1f", Double(was) / 1e6)) → \(String(format: "%.1f", Double(to) / 1e6))Mbps (지연 +\(q)ms · 유실 \(String(format: "%.1f", Double(l) / 10))%)")
                }
            }

        case .resize:
            var r = ByteReader(data, offset: off)
            guard let vw = r.u16(), let vh = r.u16(), vw > 0, vh > 0 else { return }
            let newVp = CGSize(width: Int(vw), height: Int(vh))
            guard newVp != clientViewport else { return }
            clientViewport = newVp
            log("📐 뷰포트 변경 → \(vw)x\(vh)")
            Task { await self.reconfigure() }

        case .view:
            // 본문은 디스플레이 크기에 대한 «정규화 좌표»(0~65535)다.
            // 포인트로 주고받으면 폰이 맥의 포인트 크기를 알아야 해서 한 번 더 왕복해야 한다.
            var r = ByteReader(data, offset: off)
            guard let nx = r.u16(), let ny = r.u16(), let nw = r.u16(), let nh = r.u16(),
                  nw > 0, nh > 0 else { return }
            let dw = capture.displayBounds.width, dh = capture.displayBounds.height
            guard dw > 0, dh > 0 else { return }
            let k: CGFloat = 65535
            var rect = CGRect(x: (CGFloat(nx) / k) * dw, y: (CGFloat(ny) / k) * dh,
                              width: (CGFloat(nw) / k) * dw, height: (CGFloat(nh) / k) * dh)
            // H.264 는 짝수 크기를 요구하고, 화면 밖으로 새면 캡처가 조용히 빈 프레임을 준다.
            rect.size.width  = max(64, min(rect.width.rounded(),  dw))
            rect.size.height = max(64, min(rect.height.rounded(), dh))
            rect.origin.x = min(max(0, rect.minX.rounded()), dw - rect.width)
            rect.origin.y = min(max(0, rect.minY.rounded()), dh - rect.height)
            guard rect != cropRect else { return }
            cropRect = rect
            // 폰의 핀치는 초당 수십 번 온다 — 캡처 재설정을 그대로 따라가면 스트림이 끊긴다.
            guard Date().timeIntervalSince(lastViewApply) > 0.12 else { return }
            lastViewApply = Date()
            Task { await self.applyCrop() }

        case .audioMode:
            var r = ByteReader(data, offset: off)
            guard let raw = r.u8() else { return }
            audioLeaseUntil = nil
            guard let m = AudioMode(rawValue: raw) else {
                log("⚠️ 모르는 소리 모드 \(raw) — 무시하고 지금 상태를 다시 보낸다"); sendAudioState(); return
            }
            Task { await self.setAudioMode(m, why: "클라 요청") }

        case .selectDisplay:
            var r = ByteReader(data, offset: off)
            guard let id = r.u32() else { return }
            Task { await self.selectDisplay(id) }

        case .input:
            inputQueue.async { [self] in handleInput(data, off) }

        case .inputReliable:
            guard inputReady || opts.dryInput else { return }
            peerReliable = true
            var r = ByteReader(data, offset: off)
            guard let s = r.u32(), let base = r.u32(), let seq = r.u32() else { return }
            let ready = reliable.receive(stream: s, base: base, seq: seq, body: data.subdata(in: (off + 12)..<data.count))
            var w = ByteWriter(); w.u32(s); w.u32(reliable.expected)
            udp.send(Packet.frame(.inputAck, tokenTag: tag, body: w.data))
            for d in ready { inputQueue.async { [self] in handleInput(d, 0) } }

        case .ping:
            var r = ByteReader(data, offset: off)
            guard let t = r.u64() else { return }
            // 클라가 «지금 눌려 있다고 믿는» 버튼과 대조해 끼인 버튼을 푼다.
            // 떼기 패킷 하나가 UDP 에서 유실되면 그 버튼이 영원히 눌린 채 남기 때문이다.
            if let mask = r.u8(), !peerReliable { inputQueue.async { [self] in injector?.reconcileButtons(mask: mask) } }
            var w = ByteWriter(); w.u64(t)
            udp.send(Packet.frame(.pong, tokenTag: tag, body: w.data))

        case .keyframeRequest:
            requestKeyframe()

        case .fragNack:
            // 「그 프레임의 이 조각들만 다시」. 본문: frameId(4) count(2) idx(2)×count
            var r = ByteReader(data, offset: off)
            guard let fid = r.u32(), let n = r.u16(), n > 0 else { return }
            var idxs: [Int] = []
            for _ in 0..<n { guard let i = r.u16() else { break }; idxs.append(Int(i)) }
            // 지금 내보내는 중인 프레임에서 아직 안 보낸 조각의 NACK 은 유실이 아니다 — 뺀다.
            framesLock.lock()
            let limit = fid == sendingFid ? sentUpTo : Int.max
            framesLock.unlock()
            enqueueResend(fid: fid, indices: idxs.filter { $0 < limit })

        case .bye:
            log("👋 클라이언트 종료")
            Task { await self.stopStreaming("클라이언트 종료") }

        default:
            break
        }
    }

    private func handleInput(_ data: Data, _ off: Int) {
        if opts.testMode {
            // 🧪 가짜 주입기 — 풀기만 하고 CGEvent 를 만들지 않는다. e2e 가 이 줄로 «받았다»를 확인한다.
            guard let events = InputEvent.decodeBatch(data, offset: off) else {
                log("🧪 입력 배치를 못 풀었다 — 버린다"); return
            }
            log("🧪 입력 \(events.count)개 받음(주입 안 함): \(events.map(\.label).joined(separator: " "))")
            return
        }
        if opts.dryInput, injector == nil, let ev = InputEvent.decodeBatch(data, offset: off) {   // 화면 없이 전송만 시험할 때
            ev.forEach { log("🧪 dry \($0.label)") }; return
        }
        guard let inj = injector else {
            if opts.verbose { log("⌨️  INPUT 수신했으나 injector 가 없다(스트리밍 전)") }
            return
        }
        guard let events = InputEvent.decodeBatch(data, offset: off) else {
            if opts.verbose { log("⌨️  INPUT 배치를 못 풀었다(모르는 종류·잘림) — 통째로 버린다") }
            return
        }
        if opts.dryInput {
            // 🧪 주입하지 않는다. 푼 결과(클릭의 모디파이어 포함)와 절대좌표 환산만 찍는다.
            for ev in events {
                if case .moveAbs(let x, let y) = ev {
                    let (p, b) = inj.mapAbsoluteNow(x: x, y: y)
                    log("🧪 dry abs(\(x),\(y)) → 전역 (\(Int(p.x.rounded())),\(Int(p.y.rounded()))) · 화면 원점 (\(Int(b.minX)),\(Int(b.minY))) \(Int(b.width))x\(Int(b.height))")
                } else {
                    log("🧪 dry \(ev.label)")
                }
            }
            return
        }
        for ev in events {
            switch ev {
            case .keyDown(let c, let f):   inj.keyDown(c, flags: f)
            case .keyUp(let c, let f):     inj.keyUp(c, flags: f)
            case .moveRel(let x, let y):   inj.moveRelative(dx: x, dy: y)
            case .moveAbs(let x, let y):   inj.moveAbsolute(x: x, y: y)
            case .mouseDown(let b, let f): inj.mouseDown(b, flags: f)
            case .mouseUp(let b, _):       inj.mouseUp(b)   // 떼기는 누를 때의 모디파이어를 쓴다
            case .scroll(let y, let x):    inj.scroll(dy: y, dx: x)
            case .raw(let g):              inj.raw(g)
            case .touch(let n, let x, let y, let a): TouchForwarder.shared.send(count: n, x: x, y: y, aspect: a)
            case .text(let t):             inj.endComposing(); inj.text(t)
            }
        }
        let trace = events.filter { if case .moveRel = $0 { return false }; if case .touch = $0 { return false }; if case .keyUp = $0 { return false }; if case .raw = $0 { return false }; return true }.map(\.label)
        if opts.verbose, !trace.isEmpty { log("⌨️  \(trace.joined(separator: " "))") }
    }

    // MARK: 스트리밍 시작/재설정

    /// 디스플레이 비율을 유지하면서 클라 뷰포트 안에 맞춘 스트림 크기.
    /// 왜곡보다 레터박스를 택한다 — 원격 조작에서 좌표가 어긋나는 것이 더 나쁘다.
    ///
    /// 🚨 상한은 «포인트»가 아니라 **백킹 픽셀**이다. Retina 맥에서 포인트(1512x982)를 상한으로 두면
    ///    실제로 있는 디테일(3024x1964)의 절반을 버리고, 폰이 그걸 다시 업스케일해 흐려진다.
    private func computeStreamSize(display: CGSize, backingScale: CGFloat) -> CGSize {
        let boxW = min(clientViewport.width, CGFloat(caps.streamLimit(default: opts.maxWidth)))
        let boxH = clientViewport.height
        guard display.width > 0, display.height > 0, boxW > 0, boxH > 0 else { return display }
        let scale = min(boxW / display.width, boxH / display.height, max(backingScale, 1.0))
        var w = (display.width * scale).rounded()
        var h = (display.height * scale).rounded()
        w -= w.truncatingRemainder(dividingBy: 2)
        h -= h.truncatingRemainder(dividingBy: 2)
        return CGSize(width: max(w, 160), height: max(h, 120))
    }

    /// [force] 는 폰이 화면을 바꿀 때 — 재시도 억제(3초)는 «실패가 초당 도는 것»을 막으려는 것이지
    /// 사용자의 전환을 막으려는 것이 아니다.
    ///
    /// 시작은 한 번에 하나만 돈다. 도는 중에 온 요청은 표시만 해 두고, 끝났을 때 적용된 것과 원하는 것이
    /// 다르면 한 번 더 건다 — 안 그러면 HEVC 를 모르는 폰이 HEVC 를 받은 채 굳는다.
    private func startStreaming(force: Bool = false) async {
        func enter() -> Bool {
            startGate.lock(); defer { startGate.unlock() }
            if starting { startAgain = true; if force { startAgainForce = true }; return false }
            starting = true; return true
        }
        func again() -> Bool {
            startGate.lock(); defer { startGate.unlock() }
            let need = startAgain && streaming && (startAgainForce || appliedCaps != caps || appliedViewport != clientViewport)
            startAgain = false; startAgainForce = false
            if !need { starting = false }
            return need
        }
        guard enter() else { return }
        await startOnce(force: force)
        while again() { await startOnce(force: true) }
    }

    private func startOnce(force: Bool) async {
        guard force || Date().timeIntervalSince(lastStartAttempt) > 3 else { return }
        lastStartAttempt = Date()
        setReady(false)
        let caps = self.caps, viewport = clientViewport
        do {
            // 모드를 먼저 바꾸고 «그 다음에» 크기를 읽어야 한다 — 순서가 바뀌면 옛 해상도로 스트림을 잡는다.
            // 🚨 --autoresize 는 «--display 로 명시한 화면»에만 건다.
            //    비내장 화면을 알아서 고르게 두면 사용자의 **실제 외장 모니터** 해상도를 바꿔 버린다.
            //    (2026-09-22 실측 사고: FlipAction16 이 840x525 로 바뀌고 폰이 그걸 미러링했다.
            //     DeskPad 같은 가상 화면과 진짜 모니터는 «비내장»이라는 점에서 구별되지 않는다.)
            if opts.autoResize {
                if let want = opts.displayID {
                    fitDisplay(want)
                } else {
                    log("⚠️ --autoresize 는 --display <id> 와 함께만 쓴다 — 어느 화면을 바꿀지 명시하지 않으면")
                    log("   실제 외장 모니터 해상도를 바꿔 버릴 수 있다. 이번엔 건너뛴다.")
                    log("   (목록은 --list-displays)")
                }
            }
            var displays = try await ScreenCapture.listDisplays()
            if displays.isEmpty, opts.headlessDisplay, headless == nil,
               let h = HeadlessDisplay.createIfNoDisplay(points: CGSize(width: 1512, height: 982)) {
                headless = h
                if await h.waitUntilActive() {
                    h.applyHiDPI(points: CGSize(width: 1512, height: 982))
                    // SCShareableContent 는 CG 목록보다 늦게 따라올 수 있다 — 잠깐 다시 묻는다.
                    for _ in 0..<20 where displays.isEmpty {
                        displays = try await ScreenCapture.listDisplays()
                        if displays.isEmpty { try? await Task.sleep(nanoseconds: 100_000_000) }
                    }
                } else {
                    log("⚠️ 가상 화면이 활성 목록에 나타나지 않았다")
                }
            }
            lastDisplays = displays
            guard let target = pickDisplay(displays) else {
                log(opts.headlessDisplay ? "❌ 캡처할 디스플레이가 없다(가상 화면도 실패)"
                                         : "❌ 캡처할 디스플레이가 없다 — 덮개가 닫혀 있으면 --headless-display 를 준다")
                return
            }
            let dispSize = CGSize(width: target.width, height: target.height)
            streamSize = computeStreamSize(display: dispSize, backingScale: target.backingScale)

            // 커서를 영상에서 빼는 것은 모양을 실제로 읽을 수 있을 때만 — 아니면 커서가 아예 안 보인다.
            if caps.cursor { cursorReady = await MainActor.run { _ = self.cursorWatcher.poll(); return !self.cursorWatcher.bodies.isEmpty } }
            else { cursorReady = false }
            dropHeld()
            do {
                try encoder.configure(width: Int(streamSize.width), height: Int(streamSize.height), fps: opts.fps, hevc: caps.hevc)
            } catch where caps.hevc {
                log("⚠️ HEVC 인코더 실패(\(error)) — H.264 로 보낸다")
                try encoder.configure(width: Int(streamSize.width), height: Int(streamSize.height), fps: opts.fps)
            }
            encoder.setBitrate(currentBitrate)
            streamSize = CGSize(width: encoder.width, height: encoder.height)

            cropRect = CGRect(x: 0, y: 0, width: CGFloat(target.width), height: CGFloat(target.height))
            try await capture.start(displayID: target.id, outputSize: streamSize, fps: opts.fps,
                                    showsCursor: drawCursor, sourceRect: cropRect)

            let inj = InputInjector(displayBounds: capture.displayBounds, streamSize: streamSize, target: inputTarget)
            inj.syncCursorFromSystem()
            inputQueue.async { [self] in
                injector = inj
                setInputReady(true)
                let (pid, why) = inputTarget.keyTarget()
                log("⌨️ 지금 키를 받는 앱 \(NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "모름") · 근거 \(why)")
            }

            log("🖥  캡처 \(target.name) \(target.width)x\(target.height)pt (백킹 \(target.pixelWidth)x\(target.pixelHeight)) → 스트림 \(Int(streamSize.width))x\(Int(streamSize.height)) @\(opts.fps)fps \(encoder.hevc ? "HEVC" : "H.264")\(drawCursor ? "" : " 커서분리")\(caps.report ? " 자동" : ""), \(currentBitrate/1_000_000)Mbps (버스트 상한 \((opts.burstBps > 0 ? opts.burstBps : opts.bitrate * 3)/1_000_000)Mbps)")

            sessionId = UInt32.random(in: 1...UInt32.max)
            resetSendQueue()
            appliedCaps = caps; appliedViewport = viewport
            streaming = true
            sendWelcome()
            sendDisplays()
            setReady(true)
            if caps.cursor { DispatchQueue.main.async { self.sendCursor() } }
            requestKeyframe()
        } catch {
            log("❌ 스트리밍 시작 실패: \(error)")
        }
    }

    /// 캡처를 **실제로** 내린다.
    /// 🚨 예전엔 BYE 에서 `streaming = false` 만 하고 SCStream 은 켜 둔 채였다. 그동안 맥은 계속
    ///    «화면 기록 중»이라 넷플릭스(FairPlay) 같은 DRM 영상이 검게 나왔다(2026-09-24 실측).
    private func resetRate() {
        rateLock.lock(); rate = RateController(ceiling: opts.bitrate); rateLock.unlock()
        encoder.setBitrate(opts.bitrate)
    }
    private func dropHeld() { heldLock.lock(); held = nil; lastShown = nil; heldLock.unlock() }
    private func setReady(_ on: Bool) { heldLock.lock(); ready = on; heldLock.unlock() }

    private func stopStreaming(_ reason: String) async {
        let wasCapturing = streaming || syntheticTimer != nil
        streaming = false
        sessionId = 0
        resetSendQueue()
        // 🚨 소리 모드는 세션과 함께 끝난다 — 맥 음소거를 여기서 반드시 되돌린다(BYE·10초 무응답 둘 다 이 길).
        await setAudioMode(.mac, why: reason, force: true)
        setInputReady(false)
        inputQueue.async { [self] in
            injector?.releaseOwnButton()
            injector?.releaseHeldModifiers()
            injector?.cancelGestures()
            injector = nil
        }
        udp.onReceiveQueue { [self] in
            reliable.forget()
            let (ok, dup, re, lost) = reliable.takeStats()
            if ok > 0 { log("⌨️ 입력 \(ok)묶음 · 중복 버림 \(dup) · 순서 바로잡음 \(re) · 끝내 유실 \(lost)") }
        }
        syntheticTimer?.cancel()
        syntheticTimer = nil
        await capture.stop()
        dropHeld()
        encoder.stop()
        resetRate()
        if wasCapturing { log("⏹  캡처 정지 — \(reason)") }
        if let h = headless {
            headless = nil
            selectedDisplay = nil
            log("🖥  가상 화면 \(h.id) 걷음")
        }
    }

    private func reconfigure() async {
        do {
            // 🚨 모드는 **CLI 로 명시한 화면**에만 바꾼다. 폰이 다른 화면을 골랐는데 여기서
            //    `capture.displayID` 를 넘기면 그 화면(실제 외장 모니터일 수 있다)의 해상도를 바꾼다 —
            //    2026-09-22 사고와 같은 경로다. 판정은 [shouldFit] 한 곳.
            if shouldFit(capture.displayID) { fitDisplay(capture.displayID) }
            let displays = try await ScreenCapture.listDisplays()
            guard let target = displays.first(where: { $0.id == capture.displayID }) else { return }
            let newSize = computeStreamSize(display: CGSize(width: target.width, height: target.height),
                                            backingScale: target.backingScale)
            guard newSize != streamSize else { return }
            dropHeld()
            try encoder.configure(width: Int(newSize.width), height: Int(newSize.height), fps: opts.fps, hevc: encoder.hevc)
            encoder.setBitrate(currentBitrate)
            streamSize = CGSize(width: encoder.width, height: encoder.height)
            cropRect = CGRect(x: 0, y: 0, width: CGFloat(target.width), height: CGFloat(target.height))
            try await capture.updateOutputSize(streamSize, fps: opts.fps,
                                               showsCursor: drawCursor, sourceRect: cropRect)
            let geo = (capture.displayBounds, streamSize, globalCrop())
            inputQueue.async { [self] in injector?.updateGeometry(displayBounds: geo.0, streamSize: geo.1, viewRect: geo.2) }

            sendWelcome()
            requestKeyframe()
            log("♻️  스트림 재설정 → \(Int(streamSize.width))x\(Int(streamSize.height))")
        } catch {
            log("❌ 재설정 실패: \(error)")
        }
    }

    /// 대상 디스플레이를 «폰 비율 + 작은 포인트» HiDPI 모드로 맞춘다.
    /// ⚠️ 가상 디스플레이(DeskPad 등)에 쓰라고 만든 것이다 — 맥 본 화면에 걸면 그 화면과 창 배치가 같이 바뀐다.
    /// 캡처 대상 하나를 고른다.
    /// 🚨 예전에 이 판단이 main.swift 와 Capture.swift 두 곳에 흩어져 있었고, 한쪽만 고쳐서
    ///    «본 화면을 잡는다»고 믿는 동안 실제로는 외장 모니터를 잡고 있었다(2026-09-22 사고).
    ///    이제 여기서만 고르고 그 id 를 캡처에 넘긴다.
    ///    우선순위: **폰이 고른 화면 → CLI `--display` → 주 화면.** 고른 화면이 사라졌으면 다음 순위로.
    private func pickDisplay(_ displays: [ScreenCapture.DisplayInfo]) -> ScreenCapture.DisplayInfo? {
        if let sel = selectedDisplay, let d = displays.first(where: { $0.id == sel }) { return d }
        if let want = opts.displayID, let d = displays.first(where: { $0.id == want }) { return d }
        return displays.first { $0.id == CGMainDisplayID() } ?? displays.first
    }

    /// 이 화면의 **모드(해상도)를 바꿔도 되나.** `--autoresize` 이고 **CLI 로 명시한 바로 그 화면**일 때만.
    /// 폰의 선택·주 화면·«비내장 첫 번째»는 전부 거절한다.
    private func shouldFit(_ id: CGDirectDisplayID) -> Bool {
        guard opts.autoResize, let want = opts.displayID else { return false }
        return id == want
    }

    // MARK: 디스플레이 목록·전환

    /// DISPLAYS 를 보낸다. 목록은 [lastDisplays](스트리밍을 시작할 때·꽂고 뽑을 때 갱신).
    private func sendDisplays() {
        guard udp.hasPeer, streaming, !lastDisplays.isEmpty else { return }
        udp.send(Packet.frame(.displays, tokenTag: tag, body: DisplayList.encode(displayEntries(lastDisplays))))
    }

    private func displayEntries(_ list: [ScreenCapture.DisplayInfo]) -> [DisplayList.Entry] {
        let mainID = CGMainDisplayID()
        return list.map { d -> DisplayList.Entry in
            var f: UInt8 = 0
            if d.isBuiltin { f |= DisplayList.builtin }
            if d.id == mainID { f |= DisplayList.main }
            if streaming, d.id == capture.displayID { f |= DisplayList.current }
            return DisplayList.Entry(id: d.id, width: UInt16(clamping: d.width),
                                     height: UInt16(clamping: d.height), flags: f, name: d.name)
        }
    }

    /// 폰이 «이 화면을 보여 달라»고 했다.
    private func selectDisplay(_ id: CGDirectDisplayID) async {
        guard streaming else { return }
        guard let displays = try? await ScreenCapture.listDisplays() else { return }
        lastDisplays = displays
        // 방금 조회한 목록에 있는 것만 받는다 — 폰이 들고 있는 목록은 낡았을 수 있다.
        guard displays.contains(where: { $0.id == id }) else {
            log("⚠️ 폰이 목록에 없는 디스플레이(\(id))를 골랐다 — 무시하고 목록을 다시 보낸다")
            sendDisplays(); return
        }
        guard id != capture.displayID else { sendDisplays(); return }
        selectedDisplay = id
        let name = displays.first { $0.id == id }?.name ?? "?"
        log("🖥  폰이 디스플레이 전환 → \(name) (\(id)) — 캡처 대상만 바꾼다(모드는 그대로)")
        await startStreaming(force: true)
    }

    /// 모니터를 꽂거나 뺐다.
    private func displaysChanged() async {
        guard streaming, let displays = try? await ScreenCapture.listDisplays() else { return }
        lastDisplays = displays
        log("🔌 디스플레이 구성 변경 — \(displays.map { $0.name }.joined(separator: ", "))")
        // 덮개를 열었거나 모니터를 꽂았다 — 가상 화면은 더 필요 없다. 걷고 실제 화면으로 옮긴다.
        if let h = headless, displays.contains(where: { $0.id != h.id }) {
            headless = nil
            selectedDisplay = nil
            log("🖥  실제 화면이 돌아왔다 — 가상 화면 \(h.id) 걷고 실제 화면으로 옮긴다")
            try? await Task.sleep(nanoseconds: 500_000_000)
            await startStreaming(force: true)
            return
        }
        if !displays.contains(where: { $0.id == capture.displayID }) {
            log("   보던 화면이 사라졌다 — 기본 화면으로 돌아간다")
            selectedDisplay = nil
            await startStreaming(force: true)
        } else {
            sendDisplays()
        }
    }

    private func fitDisplay(_ id: CGDirectDisplayID) {
        guard clientViewport.width > 0, clientViewport.height > 0 else { return }
        let aspect = clientViewport.width / clientViewport.height
        if let applied = ScreenCapture.fitDisplayMode(id, targetPointWidth: opts.deckPoints, aspect: aspect) {
            log("🖥  디스플레이 모드 → \(applied)  (폰 비율 \(String(format: "%.2f", aspect)))")
        } else {
            log("⚠️ 디스플레이 모드를 바꾸지 못했다 — 후보 모드가 없거나 설정이 거부됐다")
        }
    }

    /// 디스플레이 로컬 크롭 → 전역 좌표(디스플레이 원점이 음수일 수 있다).
    private func globalCrop() -> CGRect {
        let b = capture.displayBounds
        guard cropRect.width > 0 else { return b }
        return CGRect(x: b.minX + cropRect.minX, y: b.minY + cropRect.minY,
                      width: cropRect.width, height: cropRect.height)
    }

    /// 핀치/팬으로 바뀐 크롭을 캡처에 반영한다. 스트림 크기는 그대로 두므로
    /// 좁게 자를수록 그 영역이 «원본 픽셀로» 확대돼 들어간다.
    private func applyCrop() async {
        guard streaming else { return }
        do {
            try await capture.updateOutputSize(streamSize, fps: opts.fps,
                                               showsCursor: drawCursor, sourceRect: cropRect)
            let geo = (capture.displayBounds, streamSize, globalCrop())
            inputQueue.async { [self] in injector?.updateGeometry(displayBounds: geo.0, streamSize: geo.1, viewRect: geo.2) }
            requestKeyframe()
            if opts.verbose {
                log("🔍 보는 영역 → (\(Int(cropRect.minX)),\(Int(cropRect.minY))) \(Int(cropRect.width))x\(Int(cropRect.height))pt")
            }
        } catch {
            log("⚠️ 크롭 적용 실패: \(error)")
        }
    }

    private func sendWelcome() {
        var w = ByteWriter()
        w.u32(sessionId)
        w.u16(UInt16(Int(streamSize.width)))
        w.u16(UInt16(Int(streamSize.height)))
        w.u8(encoder.hevc ? 2 : 1)    // codec: 1 H.264 · 2 HEVC(청한 클라에게만)
        w.u16(UInt16(opts.fps))
        // ↓ 오디오 꼬리 8바이트(2026-11-08). 옛 클라는 앞 11바이트만 읽는다(Kotlin·iOS·DeckView 코드로 확인).
        audioCaps().encode(into: &w)
        w.u8(3)     // serverCaps: bit0 = INPUT_R · bit1 = 트랙패드 원본(raw) (2026-12-24)
        udp.send(Packet.frame(.welcome, tokenTag: tag, body: w.data))
    }

    // MARK: 오디오

    private func audioCaps() -> AudioCaps {
        var f: UInt8 = 0
        if opus != nil && !audioFailed { f |= AudioCaps.canStream }
        if opts.testMode || MacOutputMuter.canMuteDefault() { f |= AudioCaps.canMuteMac }
        return AudioCaps(flags: f, sampleRate: UInt32(OpusEncoder.sampleRate), frameMs: 20)
    }

    private func sendAudioState() {
        guard udp.hasPeer, streaming else { return }
        var f: UInt8 = 0
        if audioMode != .mac { f |= AudioState.streaming }
        if muter.isMuted { f |= AudioState.macMuted }
        if audioMode == .device, muter.didFail { f |= AudioState.muteFailed }
        if opus == nil || audioFailed { f |= AudioState.unavailable }
        let st = AudioState(mode: audioMode.rawValue, flags: f, kbps: UInt16(opts.audioKbps))
        udp.send(Packet.frame(.audioState, tokenTag: tag, body: st.encode()))
    }

    /// 소리 모드를 바꾼다. 모든 전환(클라 요청·세션 종료·리스 만료)이 이 한 곳을 지난다.
    private func setAudioMode(_ want: AudioMode, why: String, force: Bool = false) async {
        var m = want
        if m != .mac && (opus == nil || !streaming) { m = .mac }
        if m == audioMode && !force { sendAudioState(); return }
        let old = audioMode
        let on = m != .mac
        if on && old == .mac {
            opusLock.withLock { opus?.reset() }
        }
        audioMode = m
        if syntheticTimer != nil {
            on ? startSyntheticAudio() : stopSyntheticAudio()
        } else {
            do { try await capture.setAudio(on); audioFailed = false }
            catch {
                log("❌ 소리 캡처 전환 실패: \(error)")
                audioFailed = true
                audioMode = .mac
                try? await capture.setAudio(false)
            }
        }
        // await 사이에 세션이 끝났을 수 있다(BYE·무응답) — 그러면 무조건 .mac 이다.
        if !streaming { audioMode = .mac }
        // 맥 음소거는 «모드 1 이 실제로 적용됐을 때만». 그 밖의 모든 경우는 되돌린다.
        if audioMode == .device { muter.engage() } else { muter.restore(why) }
        if old != audioMode || force && old != .mac {
            log("🔊 소리 모드 \(old.rawValue) → \(audioMode.rawValue) (\(why))")
        }
        sendAudioState()
    }

    private func sendAudio(_ opusPacket: Data, timestamp: UInt32) {
        guard streaming, audioMode != .mac, udp.hasPeer else { return }
        // 새 HELLO 뒤 «다시 확인받기 전»에는 보내지 않는다 — 세션을 가져간 쪽이 오디오를 모르는 옛 클라일 수 있다.
        // (캡처·맥 음소거는 그대로 둬서, 같은 기기의 재접속이면 확인 즉시 소리가 이어진다)
        guard audioLeaseUntil == nil else { return }
        // 송신 대기열이 소리 기준을 넘었으면 이 패킷은 버린다(영상보다 먼저 물러선다). 소리는 대기열을
        // 거치지 않고 바로 나가므로 늦어지지는 않지만, 밀린 링크에 바이트를 더 얹지 않으려고 둔다.
        sendLock.lock()
        let audioOK = policy.audio(backlogMs: backlogLocked(Self.nowSec()), keyframeInFlight: keyframesInFlight > 0)
        if !audioOK { droppedAudio += 1 }
        sendLock.unlock()
        guard audioOK else { return }
        audioSeq &+= 1
        let p = AudioPacket(sessionId: sessionId, seq: audioSeq, timestamp: timestamp, frames: [opusPacket])
        let pkt = Packet.frame(.audio, tokenTag: tag, body: p.encode())
        udp.send(pkt)
        audioPackets += 1; audioBytes += pkt.count
    }

    /// 합성 모드(`--synthetic`) 전용: 440Hz −20dBFS 사인을 20ms 마다 넣는다 — TCC 권한 없이 오디오 경로를 시험한다.
    private func startSyntheticAudio() {
        guard syntheticAudioTimer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "deck.synthetic.audio"))
        t.schedule(deadline: .now() + 0.02, repeating: 0.02)
        var phase = 0.0
        t.setEventHandler { [weak self] in
            guard let self else { return }
            var s = [Float](repeating: 0, count: OpusEncoder.frameSamples * 2)
            for i in 0..<OpusEncoder.frameSamples {
                let v = Float(0.1 * sin(phase)); phase += 2 * .pi * 440 / OpusEncoder.sampleRate
                s[i * 2] = v; s[i * 2 + 1] = v
            }
            if phase > 2 * .pi * 1000 { phase = phase.truncatingRemainder(dividingBy: 2 * .pi) }
            self.opusLock.lock(); self.opus?.appendInterleaved(s); self.opusLock.unlock()
        }
        t.resume()
        syntheticAudioTimer = t
    }
    private func stopSyntheticAudio() { syntheticAudioTimer?.cancel(); syntheticAudioTimer = nil }

    // MARK: 합성 송출(시험용)

    private var syntheticTimer: DispatchSourceTimer?

    /// 캡처 없이 가짜 프레임을 보낸다. 키프레임은 `--synthetic <KB>` 크기, 델타는 `--synthetic-delta`(기본 2KB).
    /// 시험 모드에서는 키프레임을 첫 프레임과 요청받을 때만 낸다 — 그래야 e2e 가 «재요청으로 나온 키프레임»을 센다.
    /// 내용은 의미가 없다 — 재는 것은 **조각이 다 도착하는가**이지 그림이 아니다.
    private func startSynthetic() {
        guard syntheticTimer == nil else { sendWelcome(); return }
        resetSendQueue()
        // 실제 송출과 같이 세션마다 새 번호를 준다(전에는 합성 모드에서 늘 0 이었다).
        sessionId = UInt32.random(in: 1...UInt32.max)
        streaming = true
        streamSize = CGSize(width: 1748, height: 1136)
        sendWelcome()
        log("🧪 합성 모드 — 키프레임 \(opts.syntheticKB)KB (화면을 캡처하지 않는다)")
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "deck.synthetic"))
        t.schedule(deadline: .now() + 0.1, repeating: 1.0 / Double(opts.fps))
        var n = 0
        t.setEventHandler { [weak self] in
            guard let self, self.udp.hasPeer else { return }
            n += 1
            self.sendLock.lock()
            let forced = self.syntheticKeyPending; self.syntheticKeyPending = false
            self.sendLock.unlock()
            let periodic = self.opts.testMode ? n == 1 : n % (self.opts.fps * 2) == 1
            let isKey = periodic || forced   // 2초마다(시험 모드는 처음 한 번) + 요청받을 때 키프레임
            let spikeStart = Int(self.opts.syntheticSpikeAt * Double(self.opts.fps))
            let spike = self.opts.syntheticSpikeAt > 0 && n > spikeStart && n <= spikeStart + 6
            let bytes = spike ? self.opts.syntheticKB * 2048
                      : isKey ? self.opts.syntheticKB * 1024 : self.opts.syntheticDeltaKB * 1024
            self.sendVideo(Data(count: bytes), isKeyframe: isKey, encodeMs: 1)
        }
        t.resume()
        syntheticTimer = t
    }

    // MARK: 영상 송출

    /// 인코더 콜백(또는 합성 송출)에서 부른다. 대기열 판단만 하고 실제 송신은 [transmitVideo] 가 sendQueue 에서 한다.
    private func sendVideo(_ annexB: Data, isKeyframe: Bool, encodeMs: Double) {
        guard udp.hasPeer else { return }
        lastEncodeMs = encodeMs
        let now = Self.nowSec()
        sendLock.lock()
        let backlog = backlogLocked(now)
        let admit = policy.video(keyFrame: isKeyframe, backlogMs: backlog, bytes: annexB.count)
        var flushed = 0
        var logLine: String?
        if admit != .send {
            droppedFrames += 1
            if backlog > policy.effectiveVideoLimitMs {
                // 기준을 넘었다 — 아직 시작하지 않은 작업도 전부 버린다. 그 프레임들은 frameId 를 받기 전이라
                // 클라 쪽에서는 번호가 비지 않는다. 다음에 나가는 영상은 키프레임이다(SendPolicy).
                flushed = waiting.count
                droppedFrames += flushed
                sendGen &+= 1
                if now - lastDropLog > 5 {
                    lastDropLog = now
                    logLine = "⏬ 송신 대기 \(Int(backlog))ms > \(Int(policy.effectiveVideoLimitMs))ms — 대기 중이던 작업 \(flushed)개와 새 프레임을 버리고 키프레임을 기다린다"
                }
            }
        }
        let job: (UInt64, UInt64)? = admit == .send ? enqueueLocked(bytes: annexB.count, now: now) : nil
        if job != nil, isKeyframe { keyframesInFlight += 1 }
        sendLock.unlock()

        if let logLine { log(logLine) }
        if admit == .dropAndRequestKeyframe {
            if opts.testMode, opts.verbose { log("🧪 대기열 판단으로 키프레임 재요청") }
            requestKeyframe()
        }
        guard let (id, gen) = job else { return }
        sendQueue.async { [weak self] in
            guard let self else { return }
            // 보냈든 건너뛰었든 이 키프레임은 대기열을 떠난다 — 소리 기준 완화를 거둔다.
            defer { if isKeyframe { self.keyframeLeft() } }
            guard self.beginJob(id: id, gen: gen, bytes: annexB.count) else { return }
            self.transmitVideo(annexB, isKeyframe: isKeyframe)
        }
    }

    /// NACK 재전송을 대기열에 올린다. 재전송도 같은 페이싱·같은 대기열을 지난다.
    private func enqueueResend(fid: UInt32, indices: [Int]) {
        guard !indices.isEmpty else { return }
        let estimate = indices.count * Proto.maxDatagram
        let now = Self.nowSec()
        sendLock.lock()
        let backlog = backlogLocked(now)
        let ok = policy.resend(backlogMs: backlog)
        let job: (UInt64, UInt64)? = ok ? enqueueLocked(bytes: estimate, now: now) : nil
        if !ok { skippedNacks += 1 }
        sendLock.unlock()
        guard let (id, gen) = job else {
            if opts.verbose { log("↩︎ NACK fid=\(fid) — 송신 대기 \(Int(backlog))ms, 재전송 생략") }
            return
        }
        sendQueue.async { [weak self] in
            guard let self, self.beginJob(id: id, gen: gen, bytes: estimate) else { return }
            var left = estimate
            defer { self.consumed(left) }
            guard let frame = self.recentFrames.first(where: { $0.fid == fid }) else {
                // 이미 버린 프레임이다 — 되살릴 수 없으니 기준점을 새로 준다.
                if self.opts.verbose { log("↩︎ NACK fid=\(fid) — 이미 버린 프레임, 키프레임으로 대체") }
                self.requestKeyframe()
                return
            }
            let pace = self.paceUSec
            var sent = 0
            for idx in indices {
                guard idx < frame.packets.count else { break }
                let pkt = frame.packets[idx]
                self.udp.send(pkt)
                self.sentBytes += pkt.count
                let c = min(left, pkt.count); left -= c; self.consumed(c)
                sent += 1
                // 재전송도 같은 상한을 지킨다 — 안 그러면 복구가 또 버스트가 된다.
                if pace > 0, sent % 12 == 0 { usleep(pace) }
            }
            self.resentFragments += sent
            if self.opts.verbose { log("↩︎ NACK fid=\(fid) 조각 \(sent)개 재전송") }
        }
    }

    /// sendQueue 에서만 부른다. 조각으로 나눠 페이싱하며 보낸다.
    private func transmitVideo(_ annexB: Data, isKeyframe: Bool) {
        var left = annexB.count
        defer { consumed(left) }
        frameId &+= 1
        let fid = frameId

        // VIDEO 본문 머리: frameId(4) fragIdx(2) fragCount(2) flags(1) rsv(1) len(2) = 12
        let fragHeader = 12
        let chunk = Proto.maxBody - fragHeader
        let total = max(1, (annexB.count + chunk - 1) / chunk)
        guard total <= 65535 else { return }

        // 🚨 키프레임을 한 번에 쏟으면 링크가 감당 못 해 «그 프레임만» 통째로 유실된다.
        //    델타 프레임(작다)은 멀쩡히 도착하므로 「연결도 되고 수신도 되는데 화면만 깨진」 형태가 된다.
        //    IDR 이 한 번도 완성되지 않으면 디코더는 영영 시작하지 못한다.
        //
        // ★ 상한을 **목표 비트레이트에서 유도**한다. 전에는 「12조각마다 200µs」라는 상수였는데
        //   그 값이 ≈576Mbps 라 사실상 제한이 없었다(바로 위 주석은 「약 40Mbps」라고 적혀 있었다 —
        //   의도와 구현이 14배 어긋나 있었다). 같은 랜에서는 안 드러나고 **인터넷 너머에서만** 터진다.
        //
        //   2026-09-23 실측(같은 노트북에서 같은 시각, 12초·키프레임 강제):
        //     노트북(같은 랜) 키프레임 완전수신 10/10 · 조각유실   0/775  ( 0.0%)
        //     홈맥(다른 망)   키프레임 완전수신  0/8  · 조각유실 327/1210 (27.0%)
        //   평균 수신은 0.7Mbps 뿐이었다 — 대역폭이 아니라 **순간 버스트**가 원인이다.
        //
        // 이 sleep 은 sendQueue 만 막는다(인코더 콜백은 대기열에 넣고 바로 돌아간다). 큰 키프레임 하나에
        // 수십 ms 가 걸리고 그동안 뒤 프레임은 대기열에서 기다린다. 기다림이 기준을 넘으면 SendPolicy 가 버린다.
        let paceEvery = 12                 // 이 개수마다 한 번 쉰다
        let pace = paceUSec

        // 먼저 조각 패킷을 다 만들어 둔다 — NACK 이 오면 그대로 다시 보내려고 들고 있는다.
        var packets: [Data] = []
        packets.reserveCapacity(total)
        var offset = 0
        for idx in 0..<total {
            let n = min(chunk, annexB.count - offset)
            var w = ByteWriter()
            w.u32(fid)
            w.u16(UInt16(idx))
            w.u16(UInt16(total))
            w.u8(isKeyframe ? 1 : 0)
            w.u8(0)
            w.u16(UInt16(n))
            w.bytes(annexB.subdata(in: offset..<(offset + n)))
            packets.append(Packet.frame(.video, tokenTag: tag, body: w.data))
            offset += n
        }
        let frameBytes = packets.reduce(0) { $0 + $1.count }
        framesLock.lock()
        sendingFid = fid; sentUpTo = 0
        recentFrames.append((fid: fid, packets: packets, at: Date(), bytes: frameBytes))
        // 오래된 것부터 버린다 — 시간 먼저, 그 다음 총량.
        let cutoff = Date().addingTimeInterval(-recentFramesTTL)
        recentFrames.removeAll { $0.at < cutoff }
        var held = recentFrames.reduce(0) { $0 + $1.bytes }
        while held > recentFramesMaxBytes, recentFrames.count > 1 {
            held -= recentFrames.removeFirst().bytes
        }
        framesLock.unlock()

        for (idx, pkt) in packets.enumerated() {
            udp.send(pkt)
            sentBytes += pkt.count
            let c = min(left, pkt.count - Proto.headerSize - fragHeader); left -= c; consumed(c)
            // 임계를 24 → 8 로 낮춘다. 장면 전환에서는 **델타도** 커져서 같이 터진다.
            if total > 8, pace > 0, idx % paceEvery == paceEvery - 1 {
                framesLock.lock(); sentUpTo = idx + 1; framesLock.unlock()
                usleep(pace)
            }
        }
        framesLock.lock(); sentUpTo = Int.max; framesLock.unlock()
        sentFrames += 1
    }
}

// MARK: - 진입점

var opts = parseArgs()

if opts.selfTest { runSelfTest(); exit(0) }
if opts.printGolden {
    print(DisplayList.goldenHex)
    exit(0)
}
if opts.printAudioGolden {
    AudioGolden.lines.forEach { print($0) }
    exit(0)
}
if let hex = opts.decodeInputHex {
    let bytes = stride(from: 0, to: hex.count - 1, by: 2).compactMap {
        UInt8(hex[hex.index(hex.startIndex, offsetBy: $0)...].prefix(2), radix: 16)
    }
    guard let evs = InputEvent.decodeBatch(Data(bytes), offset: 0) else { print("nil"); exit(1) }
    print(evs.map(\.label).joined(separator: " "))
    exit(0)
}

if opts.listDisplays {
    Task {
        do {
            let ds = try await ScreenCapture.listDisplays()
            func pad(_ s: String, _ n: Int) -> String {
                s.count >= n ? s : s + String(repeating: " ", count: n - s.count)
            }
            print(pad("ID", 12) + pad("포인트", 14) + pad("백킹픽셀", 14) + pad("종류", 12) + "이름")
            for d in ds {
                print(pad(String(d.id), 12)
                      + pad("\(d.width)x\(d.height)", 14)
                      + pad("\(d.pixelWidth)x\(d.pixelHeight)", 14)
                      + pad(d.isBuiltin ? "내장" : "외부/가상", 12)
                      + d.name)
            }
        } catch {
            print("❌ 디스플레이 조회 실패 — 「화면 기록」 권한이 있는지 확인하라: \(error)")
            exit(1)
        }
        exit(0)
    }
    dispatchMain()
}

// 바인딩 주소를 정한다 — 기본은 Tailscale 주소, 0.0.0.0 은 명시했을 때만(BindAddress).
// 시험 모드는 인터페이스를 보지 않고 127.0.0.1 에만 연다. 127.x 가 아닌 --bind 는 거절한다.
if opts.testMode {
    let b = opts.bindExplicit ?? BindAddress.loopback
    guard b.hasPrefix("127.") else {
        FileHandle.standardError.write("❌ 시험 모드(DECKD_TEST_MODE=1)는 127.x 에만 연다 — --bind \(b) 거절\n".data(using: .utf8)!)
        exit(2)
    }
    guard !opts.token.isEmpty else {
        FileHandle.standardError.write("❌ 시험 모드는 --token 이 필요하다(토큰 파일을 만들거나 읽지 않는다)\n".data(using: .utf8)!)
        exit(2)
    }
    opts.bind = b
} else {
    let bindDecision = BindAddress.decide(explicit: opts.bindExplicit, interfaces: ipv4Interfaces())
    opts.bind = bindDecision.address
    bindDecision.warnings.forEach { log($0) }
}

let token = loadOrCreateToken(opts.token)

if !opts.testMode && !InputInjector.accessibilityGranted() {
    log("⚠️ 「손쉬운 사용」 권한이 없다 — 키보드·마우스 주입이 조용히 무시된다.")
    log("   시스템 설정 → 개인정보 보호 및 보안 → 손쉬운 사용 에서 이 터미널 앱을 허용할 것.")
    InputInjector.promptForAccessibility()
}

// 종료할 때 «내가 바꾼 것»은 되돌린다. 안 그러면 사용자가 원인 모를 해상도로 계속 쓰게 된다.
func installCleanup() {
    for sig in [SIGINT, SIGTERM] {
        signal(sig, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        src.setEventHandler {
            log("🧹 종료 — 바꿨던 디스플레이 모드·맥 음소거를 되돌린다")
            ScreenCapture.restoreOriginalModes()
            exitHooks.forEach { $0() }
            exit(0)
        }
        src.resume()
        signalSources.append(src)
    }
    atexit { ScreenCapture.restoreOriginalModes(); exitHooks.forEach { $0() } }
}
var signalSources: [DispatchSourceSignal] = []
/// 종료 때 되돌릴 것들(맥 음소거 등). 크래시(SIGKILL·세그폴트)는 여기 안 온다 → 복원 파일이 다음 기동에서 맡는다.
nonisolated(unsafe) var exitHooks: [() -> Void] = []

do {
    let server = try DeckServer(opts: opts, token: token)
    exitHooks.append { [weak server] in server?.muter.restore("프로세스 종료") }
    installCleanup()
    server.run()
    log("🔑 토큰 태그 \(Packet.tokenTag(token).map { String(format: "%02x", $0) }.joined())")
    // 🚨 dispatchMain() 이 아니라 메인 «런루프»를 돌린다. 런루프가 없으면 분산 알림이 배달되지 않아
    //    TIS 의 «지금 입력 소스» 캐시가 기동 때 값에 얼어붙는다 — 한국어로 바꿔도 계속 ABC 로 읽혔다
    //    (2026-10-12, 한글 조합이 영영 안 켜진 원인). 메인 큐 작업은 런루프에서도 그대로 돈다.
    CFRunLoopRun()
} catch {
    log("❌ 기동 실패: \(error)")
    exit(1)
}
