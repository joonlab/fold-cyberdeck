/// 송신 대기열이 밀렸을 때 무엇을 버릴지 정한다(소켓·시계에 기대지 않는 순수 로직).
///
/// deckd 는 영상 조각을 버스트 상한(`--burst-mbps`)에 맞춰 천천히 내보낸다. 인코더가 그보다 빨리
/// 프레임을 내면 아직 못 보낸 프레임이 대기열에 쌓이고, 쌓인 만큼 화면이 늦게 도착한다.
/// 늦은 영상은 보여 줘도 쓸모가 없으므로, 대기열이 기준 시간을 넘으면 새로 들어오는 영상을 버리고
/// 키프레임을 요청한다. 델타 프레임은 앞 프레임에 기대므로 하나만 골라 버릴 수 없다 — 한 번 버리기
/// 시작하면 다음 키프레임까지 계속 버린다.
///
/// 구조는 Unison(MIT)의 `SendPolicy`(android/core mirror/MirrorRules.kt)를 참고했다. 차이:
/// Unison 은 TCP 소켓 버퍼의 «바이트»로 재고, 여기서는 deckd 자체 대기열의 «대기 시간(ms)»으로 잰다.
///
/// 키프레임 크기에 맞춘 기준(2026-12 추가)
/// - 키프레임 하나를 보내는 시간이 기준(300ms)에 가까우면, 키프레임을 넣는 순간 대기열이 기준을 넘는다.
///   그러면 바로 뒤 델타가 버려지고 키프레임을 또 요청해서, 키프레임만 나가고 델타는 하나도 못 나가는
///   순환이 생긴다(예: 버스트 12Mbps · 키프레임 450KB = 송신 300ms).
/// - 그래서 영상 기준 = max(videoLimitMs, 키프레임 송신 예상 시간 × 1.5) 로 둔다.
///   키프레임 송신 예상 시간 = 마지막 키프레임 바이트 × 8 ÷ 버스트 상한(`drainBps`).
/// - 버린 뒤 키프레임을 다시 요청하는 시점도 «키프레임이 들어갈 자리가 생겼을 때»로 미룬다.
///   (대기 시간 + 키프레임 송신 시간 ≤ 영상 기준) 1.5배의 나머지 0.5배가 그 자리다.
/// - 키프레임을 보내는 동안에는 소리 기준을 그 키프레임 송신 시간만큼 올린다. 키프레임 한 장 때문에
///   소리가 매번 끊기지 않게 하려는 것이다.
/// - 키프레임 크기를 아직 모르거나 `drainBps` 가 0 이면 예전과 똑같이 동작한다.
public struct SendPolicy: Sendable {
    public enum VideoAdmit: Equatable, Sendable {
        /// 대기열에 넣는다.
        case send
        /// 버린다(이미 버리는 중이거나, 키프레임이라 따로 요청할 필요가 없을 때).
        case drop
        /// 버리고 인코더에 키프레임을 요청한다.
        case dropAndRequestKeyframe
    }

    /// 영상 대기열이 이 시간을 넘으면 영상을 버린다.
    public let videoLimitMs: Double
    /// 대기열이 이 시간을 넘으면 소리 패킷을 버린다. 영상보다 낮게 둬서 소리가 먼저 물러선다.
    public let audioLimitMs: Double

    /// 대기열이 빠지는 속도(버스트 상한, bps). 0 이면 키프레임 크기를 기준에 반영하지 않는다.
    public let drainBps: Int
    /// 영상 기준을 키프레임 송신 시간의 몇 배 이상으로 둘지.
    public static let keyframeHeadroom = 1.5

    private var dropping = false
    /// 밀려 있는 동안 요청한 키프레임은 대개 그 자리에서 같이 버려진다 — 대기열이 풀리면 한 번 더 요청한다.
    private var askOnDrain = false
    /// 마지막으로 본 키프레임 크기(바이트). 0 이면 아직 모른다.
    public private(set) var keyframeBytes = 0

    public init(videoLimitMs: Double = 300, audioLimitMs: Double = 200, drainBps: Int = 0) {
        self.videoLimitMs = videoLimitMs
        self.audioLimitMs = audioLimitMs
        self.drainBps = drainBps
    }

    /// 바이트 수를 버스트 상한으로 보내는 데 걸리는 시간(ms). 상한이 0 이면 0.
    public func sendMs(bytes: Int) -> Double {
        drainBps > 0 ? Double(max(0, bytes)) * 8 * 1000 / Double(drainBps) : 0
    }

    /// 마지막 키프레임을 보내는 데 걸리는 예상 시간(ms).
    public var keyframeSendMs: Double { sendMs(bytes: keyframeBytes) }

    /// 실제로 쓰는 영상 기준 = max(videoLimitMs, 키프레임 송신 시간 × 1.5).
    public var effectiveVideoLimitMs: Double {
        max(videoLimitMs, keyframeSendMs * Self.keyframeHeadroom)
    }

    /// 지금 버리는 중인가(다음 키프레임을 기다리는 중).
    public var isDropping: Bool { dropping }

    /// 인코더가 낸 프레임 하나를 받을지 정한다.
    /// - Parameters:
    ///   - backlogMs: 이 프레임이 지금 대기열에 들어가면 보내기 시작할 때까지 기다릴 시간.
    ///   - bytes: 프레임 크기. 키프레임이면 이 값으로 키프레임 송신 시간을 새로 잡는다(0 이면 그대로 둔다).
    public mutating func video(keyFrame: Bool, backlogMs: Double, bytes: Int = 0) -> VideoAdmit {
        if keyFrame, bytes > 0 { keyframeBytes = bytes }
        let limit = effectiveVideoLimitMs
        // 키프레임 크기를 알 때는, 키프레임이 들어가도 기준을 넘지 않을 만큼 빠졌을 때만 키프레임을 받거나 요청한다.
        let knowsKeyframe = keyframeSendMs > 0
        let roomForKeyframe = backlogMs + keyframeSendMs <= limit
        if backlogMs > limit {
            askOnDrain = true
            if dropping { return .drop }
            dropping = true
            // 크기를 알면 지금 요청해도 그 키프레임은 들어갈 자리가 없다 — 풀린 뒤에 요청한다.
            return keyFrame || knowsKeyframe ? .drop : .dropAndRequestKeyframe
        }
        if dropping {
            if !keyFrame {
                if !askOnDrain { return .drop }
                if knowsKeyframe && !roomForKeyframe { return .drop }
                askOnDrain = false
                return .dropAndRequestKeyframe
            }
            if knowsKeyframe && !roomForKeyframe {
                // 이 키프레임을 넣으면 바로 기준을 넘어 뒤 델타가 다시 버려진다. 버리고 자리가 나면 다시 요청한다.
                askOnDrain = true
                return .drop
            }
            dropping = false
        }
        askOnDrain = false
        return .send
    }

    /// 소리 패킷 하나를 보낼지. 소리는 서로 기대지 않으므로 패킷마다 따로 판단한다.
    /// - Parameter keyframeInFlight: 대기열에 키프레임이 들어 있거나 보내는 중이면 true.
    ///   그동안은 기준을 그 키프레임 송신 시간만큼 올린다.
    public func audio(backlogMs: Double, keyframeInFlight: Bool = false) -> Bool {
        backlogMs <= audioLimitMs + (keyframeInFlight ? keyframeSendMs : 0)
    }

    /// NACK 재전송을 할지. 대기열이 영상 기준을 넘었으면 그 조각은 도착해도 늦다 —
    /// 재전송은 대기열만 더 늘리므로 건너뛴다(그 사이 버리기 로직이 키프레임을 요청한다).
    public func resend(backlogMs: Double) -> Bool { backlogMs <= effectiveVideoLimitMs }

    /// 대기열 상태에서 «지금 넣으면 얼마나 기다리나»를 ms 로 추정한다.
    ///
    /// 두 값 중 큰 쪽을 쓴다.
    /// - `queuedBytes` 를 버스트 상한(`drainBps`)으로 다 내보내는 데 걸리는 시간
    /// - 대기열 맨 앞 항목이 이미 기다린 시간(`oldestWaitMs`) — 스레드가 늦게 깨는 경우까지 잡는다
    public static func backlogMs(queuedBytes: Int, drainBps: Int, oldestWaitMs: Double) -> Double {
        let drain = drainBps > 0 ? Double(max(0, queuedBytes)) * 8 * 1000 / Double(drainBps) : 0
        return max(drain, max(0, oldestWaitMs))
    }
}
