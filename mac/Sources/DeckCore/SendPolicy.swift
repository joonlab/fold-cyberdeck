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

    private var dropping = false
    /// 밀려 있는 동안 요청한 키프레임은 대개 그 자리에서 같이 버려진다 — 대기열이 풀리면 한 번 더 요청한다.
    private var askOnDrain = false

    public init(videoLimitMs: Double = 300, audioLimitMs: Double = 200) {
        self.videoLimitMs = videoLimitMs
        self.audioLimitMs = audioLimitMs
    }

    /// 지금 버리는 중인가(다음 키프레임을 기다리는 중).
    public var isDropping: Bool { dropping }

    /// 인코더가 낸 프레임 하나를 받을지 정한다.
    /// - Parameter backlogMs: 이 프레임이 지금 대기열에 들어가면 보내기 시작할 때까지 기다릴 시간.
    public mutating func video(keyFrame: Bool, backlogMs: Double) -> VideoAdmit {
        if backlogMs > videoLimitMs {
            askOnDrain = true
            if dropping { return .drop }
            dropping = true
            return keyFrame ? .drop : .dropAndRequestKeyframe
        }
        if dropping {
            if !keyFrame {
                if !askOnDrain { return .drop }
                askOnDrain = false
                return .dropAndRequestKeyframe
            }
            dropping = false
        }
        askOnDrain = false
        return .send
    }

    /// 소리 패킷 하나를 보낼지. 소리는 서로 기대지 않으므로 패킷마다 따로 판단한다.
    public func audio(backlogMs: Double) -> Bool { backlogMs <= audioLimitMs }

    /// NACK 재전송을 할지. 대기열이 영상 기준을 넘었으면 그 조각은 도착해도 늦다 —
    /// 재전송은 대기열만 더 늘리므로 건너뛴다(그 사이 버리기 로직이 키프레임을 요청한다).
    public func resend(backlogMs: Double) -> Bool { backlogMs <= videoLimitMs }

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
