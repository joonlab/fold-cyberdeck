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
}
