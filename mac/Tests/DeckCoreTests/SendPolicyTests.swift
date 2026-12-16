import XCTest
@testable import DeckCore

final class SendPolicyTests: XCTestCase {
    func testUnderLimitSendsEverything() {
        var p = SendPolicy()
        XCTAssertEqual(p.video(keyFrame: true, backlogMs: 0), .send)
        XCTAssertEqual(p.video(keyFrame: false, backlogMs: 120), .send)
        XCTAssertEqual(p.video(keyFrame: false, backlogMs: 300), .send)   // 경계값은 보낸다
        XCTAssertFalse(p.isDropping)
    }

    func testOverLimitDropsDeltasUntilKeyframe() {
        var p = SendPolicy()
        XCTAssertEqual(p.video(keyFrame: false, backlogMs: 301), .dropAndRequestKeyframe)
        XCTAssertTrue(p.isDropping)
        // 아직 밀려 있다 — 키프레임 요청을 되풀이하지 않고 버리기만 한다
        XCTAssertEqual(p.video(keyFrame: false, backlogMs: 400), .drop)
        // 대기열이 풀렸다. 밀린 동안 요청한 키프레임은 버려졌을 수 있으니 한 번 더 요청한다
        XCTAssertEqual(p.video(keyFrame: false, backlogMs: 10), .dropAndRequestKeyframe)
        // 그 뒤 델타는 그냥 버린다(요청은 한 번만)
        XCTAssertEqual(p.video(keyFrame: false, backlogMs: 10), .drop)
        // 키프레임이 오면 다시 보낸다
        XCTAssertEqual(p.video(keyFrame: true, backlogMs: 10), .send)
        XCTAssertFalse(p.isDropping)
        XCTAssertEqual(p.video(keyFrame: false, backlogMs: 10), .send)
    }

    func testKeyframeArrivingWhileOverLimitIsDroppedWithoutExtraRequest() {
        var p = SendPolicy()
        XCTAssertEqual(p.video(keyFrame: true, backlogMs: 500), .drop)
        XCTAssertTrue(p.isDropping)
        // 풀린 뒤 첫 델타에서 키프레임을 요청한다
        XCTAssertEqual(p.video(keyFrame: false, backlogMs: 0), .dropAndRequestKeyframe)
        XCTAssertEqual(p.video(keyFrame: true, backlogMs: 0), .send)
    }

    func testKeyframeRightAfterDrainIsSentWithoutExtraRequest() {
        var p = SendPolicy()
        _ = p.video(keyFrame: false, backlogMs: 900)
        XCTAssertEqual(p.video(keyFrame: true, backlogMs: 0), .send)
        XCTAssertEqual(p.video(keyFrame: false, backlogMs: 0), .send)
    }

    func testAudioHasItsOwnLowerLimit() {
        let p = SendPolicy()
        XCTAssertTrue(p.audio(backlogMs: 0))
        XCTAssertTrue(p.audio(backlogMs: 200))
        XCTAssertFalse(p.audio(backlogMs: 201))
        // 영상은 아직 보내는 구간에서 소리가 먼저 물러선다
        var v = SendPolicy()
        XCTAssertEqual(v.video(keyFrame: false, backlogMs: 250), .send)
        XCTAssertFalse(p.audio(backlogMs: 250))
    }

    func testResendFollowsVideoLimit() {
        let p = SendPolicy()
        XCTAssertTrue(p.resend(backlogMs: 300))
        XCTAssertFalse(p.resend(backlogMs: 301))
    }

    func testCustomLimits() {
        var p = SendPolicy(videoLimitMs: 100, audioLimitMs: 50)
        XCTAssertEqual(p.video(keyFrame: false, backlogMs: 101), .dropAndRequestKeyframe)
        XCTAssertFalse(p.audio(backlogMs: 51))
    }

    func testBacklogEstimate() {
        // 30Mbps 로 375,000 바이트 = 100ms
        XCTAssertEqual(SendPolicy.backlogMs(queuedBytes: 375_000, drainBps: 30_000_000, oldestWaitMs: 0), 100, accuracy: 0.001)
        // 맨 앞 항목이 더 오래 기다렸으면 그 값
        XCTAssertEqual(SendPolicy.backlogMs(queuedBytes: 375_000, drainBps: 30_000_000, oldestWaitMs: 250), 250, accuracy: 0.001)
        XCTAssertEqual(SendPolicy.backlogMs(queuedBytes: 0, drainBps: 30_000_000, oldestWaitMs: 0), 0)
        // 상한이 0(잘못된 설정)이면 바이트로는 추정하지 않는다
        XCTAssertEqual(SendPolicy.backlogMs(queuedBytes: 1_000, drainBps: 0, oldestWaitMs: 5), 5)
        XCTAssertEqual(SendPolicy.backlogMs(queuedBytes: -5, drainBps: 1_000, oldestWaitMs: -1), 0)
    }

    // MARK: 키프레임 크기에 맞춘 기준

    func testEffectiveLimitFollowsKeyframeSize() {
        // 12Mbps 로 450,000 바이트 = 300ms → 기준 = max(300, 450) = 450ms
        var p = SendPolicy(drainBps: 12_000_000)
        XCTAssertEqual(p.effectiveVideoLimitMs, 300, accuracy: 0.001)   // 키프레임 크기를 모르면 기본값
        XCTAssertEqual(p.video(keyFrame: true, backlogMs: 0, bytes: 450_000), .send)
        XCTAssertEqual(p.keyframeSendMs, 300, accuracy: 0.001)
        XCTAssertEqual(p.effectiveVideoLimitMs, 450, accuracy: 0.001)
        // 작은 키프레임이면 기본 300ms 가 그대로 이긴다
        var q = SendPolicy(drainBps: 12_000_000)
        _ = q.video(keyFrame: true, backlogMs: 0, bytes: 60_000)          // 40ms
        XCTAssertEqual(q.effectiveVideoLimitMs, 300, accuracy: 0.001)
        // 상한이 0 이면 크기를 반영하지 않는다(예전 동작)
        var r = SendPolicy()
        _ = r.video(keyFrame: true, backlogMs: 0, bytes: 450_000)
        XCTAssertEqual(r.effectiveVideoLimitMs, 300, accuracy: 0.001)
        // 재전송도 같은 기준을 따른다
        XCTAssertTrue(p.resend(backlogMs: 450))
        XCTAssertFalse(p.resend(backlogMs: 451))
    }

    func testAudioLimitRelaxedWhileKeyframeInFlight() {
        var p = SendPolicy(drainBps: 12_000_000)
        _ = p.video(keyFrame: true, backlogMs: 0, bytes: 450_000)         // 300ms
        XCTAssertFalse(p.audio(backlogMs: 290))                           // 키프레임이 없으면 200ms 기준
        XCTAssertTrue(p.audio(backlogMs: 290, keyframeInFlight: true))    // 보내는 동안은 200 + 300
        XCTAssertTrue(p.audio(backlogMs: 500, keyframeInFlight: true))
        XCTAssertFalse(p.audio(backlogMs: 501, keyframeInFlight: true))
    }

    func testRequestIsDeferredUntilKeyframeFits() {
        var p = SendPolicy(drainBps: 12_000_000)
        _ = p.video(keyFrame: true, backlogMs: 0, bytes: 450_000)         // 키프레임 300ms, 기준 450ms
        // 기준을 넘었다 — 지금 요청해도 그 키프레임은 들어갈 자리가 없으니 버리기만 한다
        XCTAssertEqual(p.video(keyFrame: false, backlogMs: 600), .drop)
        // 기준 아래로 내려왔지만 키프레임(300ms)이 들어가면 다시 넘는다 — 아직 요청하지 않는다
        XCTAssertEqual(p.video(keyFrame: false, backlogMs: 400), .drop)
        // 이때 도착한 키프레임도 넣으면 넘치므로 버린다
        XCTAssertEqual(p.video(keyFrame: true, backlogMs: 200, bytes: 450_000), .drop)
        // 자리가 났다(150 + 300 ≤ 450) — 이제 한 번 요청한다
        XCTAssertEqual(p.video(keyFrame: false, backlogMs: 150), .dropAndRequestKeyframe)
        XCTAssertEqual(p.video(keyFrame: false, backlogMs: 120), .drop)
        XCTAssertEqual(p.video(keyFrame: true, backlogMs: 100, bytes: 450_000), .send)
        XCTAssertFalse(p.isDropping)
        // 키프레임을 넣은 뒤의 대기(100 + 300 - 33)는 기준 안이라 델타가 나간다
        XCTAssertEqual(p.video(keyFrame: false, backlogMs: 367), .send)
    }

    /// 순환 재현: 버스트 12Mbps · 키프레임 450KB(송신 300ms) · 30fps · 델타 8KB.
    /// 장면 전환으로 큰 델타 하나가 대기열을 300ms 넘게 밀어 버리기가 시작된다.
    /// 예전 규칙(기준 300ms 고정, 풀리자마자 요청)에서는 그 뒤로 키프레임만 나가고 델타는 하나도 못 나간다.
    func testKeyframeOnlyLoopIsReproducedWithFixedLimitAndGoneWithKeyframeAwareLimit() {
        let old = Self.simulate(SendPolicy(videoLimitMs: 300, audioLimitMs: 200))
        XCTAssertGreaterThan(old.keyframesSent, 10, "예전 규칙: 키프레임은 계속 나간다")
        XCTAssertEqual(old.deltasSent, 0, "예전 규칙: 델타가 하나도 못 나간다(순환)")
        XCTAssertGreaterThan(old.keyframeRequests, 10)

        let new = Self.simulate(SendPolicy(videoLimitMs: 300, audioLimitMs: 200, drainBps: 12_000_000))
        XCTAssertLessThanOrEqual(new.keyframesSent, 2, "새 규칙: 키프레임은 회복에 한두 장이면 된다")
        XCTAssertGreaterThan(new.deltasSent, 130, "새 규칙: 뒤 5초(150프레임) 대부분이 델타로 나간다")
        XCTAssertLessThanOrEqual(new.keyframeRequests, 2)
        // 소리: 키프레임이 대기열에 있는 동안(10초 전체) 소리 패킷이 몇 개 통과하나
        XCTAssertGreaterThan(new.audioDuringKeyframe, 0)
        XCTAssertEqual(new.audioOkRelaxed, new.audioDuringKeyframe, "새 규칙: 키프레임을 보내는 동안에도 소리가 나간다")
        XCTAssertLessThan(new.audioOkPlain, new.audioDuringKeyframe, "완화가 없으면 같은 구간에서 소리가 버려진다")
        XCTAssertEqual(old.audioOkRelaxed, old.audioOkPlain, "예전 규칙(상한 0)은 완화하지 않는다")
    }

    struct SimResult {
        var keyframesSent = 0, deltasSent = 0, keyframeRequests = 0       // 뒤 5초
        var audioDuringKeyframe = 0, audioOkRelaxed = 0, audioOkPlain = 0  // 10초 전체
    }

    /// 대기열을 바이트로만 본 단순 모형. 10초 동안 30fps 로 돌리고 뒤 5초를 센다.
    /// - 대기열은 버스트 상한(12Mbps = 프레임 간격마다 50,000바이트)으로 빠진다.
    /// - 키프레임을 요청하면 다음 프레임이 키프레임이다(그 사이 인코더는 델타를 내지 않는다).
    /// - 0.5초째에 장면 전환으로 600KB 델타가 하나 나온다.
    static func simulate(_ start: SendPolicy) -> SimResult {
        var p = start
        let burst = 12_000_000.0
        let fps = 30
        let drainPerFrame = burst / 8 / Double(fps)
        var queued = 0.0
        var keyframeLeft = 0.0                  // 대기열 안에 남은 키프레임 바이트(FIFO 라 앞부분만 정확하지 않아도 된다)
        var askKey = true                       // 처음은 키프레임
        var res = SimResult()
        for n in 0..<(fps * 10) {
            let drained = min(queued, drainPerFrame)
            queued -= drained
            keyframeLeft = max(0, keyframeLeft - drained)
            let backlog = queued * 8 * 1000 / burst
            // 소리 한 패킷: 이 시점에 키프레임이 대기열에 남아 있으면 «보내는 중»
            if keyframeLeft > 0 {
                res.audioDuringKeyframe += 1
                if p.audio(backlogMs: backlog, keyframeInFlight: true) { res.audioOkRelaxed += 1 }
                if p.audio(backlogMs: backlog) { res.audioOkPlain += 1 }
            }
            let isKey = askKey
            askKey = false
            let bytes = isKey ? 450_000 : (n == fps / 2 ? 600_000 : 8_000)
            switch p.video(keyFrame: isKey, backlogMs: backlog, bytes: isKey ? bytes : 0) {
            case .send:
                queued += Double(bytes)
                if isKey { keyframeLeft = queued }
                if n >= fps * 5 { if isKey { res.keyframesSent += 1 } else { res.deltasSent += 1 } }
            case .drop:
                break
            case .dropAndRequestKeyframe:
                askKey = true
                if n >= fps * 5 { res.keyframeRequests += 1 }
            }
        }
        return res
    }
}
