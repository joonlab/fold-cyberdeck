import XCTest
@testable import DeckCore

final class BindAddressTests: XCTestCase {
    typealias I = BindAddress.Interface

    func testTailscaleRange() {
        XCTAssertTrue(BindAddress.isTailscale("100.64.0.1"))
        XCTAssertTrue(BindAddress.isTailscale("100.127.255.254"))
        XCTAssertFalse(BindAddress.isTailscale("100.63.255.255"))
        XCTAssertFalse(BindAddress.isTailscale("100.128.0.1"))
        XCTAssertFalse(BindAddress.isTailscale("192.168.0.10"))
        XCTAssertFalse(BindAddress.isTailscale("100.64.0"))
        XCTAssertFalse(BindAddress.isTailscale("100.64.0.256"))
        XCTAssertFalse(BindAddress.isTailscale("garbage"))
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

    func testDefaultFallsBackToAnyCgnatWhenNoUtun() {
        let d = BindAddress.decide(explicit: nil, interfaces: [
            I(name: "en0", ipv4: "192.168.0.10"),
            I(name: "en5", ipv4: "100.64.0.9"),
        ])
        XCTAssertEqual(d.address, "100.64.0.9")
        XCTAssertEqual(d.source, .tailscale)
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
