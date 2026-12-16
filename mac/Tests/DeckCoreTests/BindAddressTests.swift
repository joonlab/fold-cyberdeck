import XCTest
@testable import DeckCore

final class BindAddressTests: XCTestCase {
    typealias I = BindAddress.Interface

    func testCgnatRange() {
        XCTAssertTrue(BindAddress.isCGNAT("100.64.0.1"))
        XCTAssertTrue(BindAddress.isCGNAT("100.127.255.254"))
        XCTAssertFalse(BindAddress.isCGNAT("100.63.255.255"))
        XCTAssertFalse(BindAddress.isCGNAT("100.128.0.1"))
        XCTAssertFalse(BindAddress.isCGNAT("192.168.0.10"))
        XCTAssertFalse(BindAddress.isCGNAT("100.64.0"))
        XCTAssertFalse(BindAddress.isCGNAT("100.64.0.256"))
        XCTAssertFalse(BindAddress.isCGNAT("garbage"))
    }

    func testTailscaleNeedsUtunAndCgnat() {
        XCTAssertTrue(BindAddress.isTailscale(I(name: "utun4", ipv4: "100.64.0.2")))
        XCTAssertTrue(BindAddress.isTailscale(I(name: "utun0", ipv4: "100.127.0.1")))
        XCTAssertFalse(BindAddress.isTailscale(I(name: "en0", ipv4: "100.64.0.2")))      // 핫스팟 CGNAT
        XCTAssertFalse(BindAddress.isTailscale(I(name: "bridge100", ipv4: "100.64.0.2")))
        XCTAssertFalse(BindAddress.isTailscale(I(name: "utun4", ipv4: "10.0.0.2")))      // 다른 VPN
        XCTAssertFalse(BindAddress.isTailscale(I(name: "xutun1", ipv4: "100.64.0.2")))
    }

    func testDefaultPicksTailscaleOnUtun() {
        let d = BindAddress.decide(explicit: nil, interfaces: [
            I(name: "lo0", ipv4: "127.0.0.1"),
            I(name: "en0", ipv4: "192.168.0.10"),
            I(name: "en5", ipv4: "100.64.0.9"),     // 다른 CGNAT 망(예: 통신사)
            I(name: "utun4", ipv4: "100.64.0.2"),
        ])
        XCTAssertEqual(d.address, "100.64.0.2")
        XCTAssertEqual(d.source, .tailscale)
        XCTAssertTrue(d.warnings.isEmpty)
    }

    func testHotspotCgnatOnEn0IsNotTailscale() {
        // 휴대폰 핫스팟에 붙으면 en0 가 100.64/10 주소를 받는다. Tailscale 이 꺼져 있으면 utun 은 없다.
        let d = BindAddress.decide(explicit: nil, interfaces: [
            I(name: "lo0", ipv4: "127.0.0.1"),
            I(name: "en0", ipv4: "100.64.0.9"),
        ])
        XCTAssertEqual(d.address, "127.0.0.1")
        XCTAssertEqual(d.source, .loopbackFallback)
        XCTAssertTrue(d.warnings.contains { $0.contains("en0 100.64.0.9") }, "\(d.warnings)")
    }

    func testHotspotCgnatListedBeforeUtunStillPicksUtun() {
        let d = BindAddress.decide(explicit: nil, interfaces: [
            I(name: "en0", ipv4: "100.64.0.9"),
            I(name: "utun3", ipv4: "10.8.0.2"),      // 다른 VPN
            I(name: "utun6", ipv4: "100.64.0.2"),
        ])
        XCTAssertEqual(d.address, "100.64.0.2")
        XCTAssertEqual(d.source, .tailscale)
    }

    func testOtherVpnOnUtunIsNotTailscale() {
        let d = BindAddress.decide(explicit: nil, interfaces: [
            I(name: "en0", ipv4: "192.168.0.10"),
            I(name: "utun3", ipv4: "10.8.0.2"),
        ])
        XCTAssertEqual(d.address, "127.0.0.1")
        XCTAssertEqual(d.source, .loopbackFallback)
    }

    func testDefaultWithoutTailscaleIsLoopbackWithWarning() {
        let d = BindAddress.decide(explicit: nil, interfaces: [
            I(name: "lo0", ipv4: "127.0.0.1"),
            I(name: "en0", ipv4: "192.168.0.10"),
        ])
        XCTAssertEqual(d.address, "127.0.0.1")
        XCTAssertEqual(d.source, .loopbackFallback)
        XCTAssertFalse(d.warnings.isEmpty)
    }

    func testNeverDefaultsToAny() {
        let d = BindAddress.decide(explicit: nil, interfaces: [])
        XCTAssertNotEqual(d.address, "0.0.0.0")
    }

    func testExplicitAnyWarns() {
        let d = BindAddress.decide(explicit: "0.0.0.0", interfaces: [I(name: "utun4", ipv4: "100.64.0.2")])
        XCTAssertEqual(d.address, "0.0.0.0")
        XCTAssertEqual(d.source, .explicit)
        XCTAssertFalse(d.warnings.isEmpty)
    }

    func testExplicitOtherAddressIsSilent() {
        let d = BindAddress.decide(explicit: "192.168.0.10", interfaces: [I(name: "utun4", ipv4: "100.64.0.2")])
        XCTAssertEqual(d.address, "192.168.0.10")
        XCTAssertTrue(d.warnings.isEmpty)
    }
}
