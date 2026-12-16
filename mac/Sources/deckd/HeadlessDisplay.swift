import Foundation
import CoreGraphics
import CGVirtualDisplayPrivate

/// 캡처할 화면이 하나도 없을 때 붙이는 가상 화면.
///
/// 왜 필요한가 — 맥북 덮개를 닫고 외장 모니터도 없으면 활성 디스플레이가 0개가 된다.
/// ScreenCaptureKit 이 빈 목록을 돌려주니 deckd 는 «캡처할 디스플레이가 없다»만 찍고 폰은 영영 못 붙는다.
/// (2026-12 실측: 덮개를 닫아 둔 맥에서 덮개를 닫은 뒤부터 접속 실패. 활성 목록 [] · 온라인 [1])
///
/// 규칙
/// - `--headless-display` 를 준 맥에서만, **활성 디스플레이가 0개일 때만** 만든다.
///   사용자가 보고 있는 실제 모니터가 하나라도 있으면 아무것도 하지 않는다(환경을 바꾸는 동작은 대상이 분명할 때만).
/// - deckd 프로세스가 이 객체를 쥐고 있는 동안만 존재한다. 세션이 끝나면 참조를 놓아(`headless = nil`) 걷는다.
///   프로세스가 죽어도 WindowServer 가 저절로 걷는다 — 남는 설정이 없다.
final class HeadlessDisplay {
    private let display: CGVirtualDisplay
    var id: CGDirectDisplayID { display.displayID }

    /// - Parameters:
    ///   - points: 포인트 크기. 기본은 14" 맥북 본 화면과 같은 1512x982 — 창 배치가 덮개를 열었을 때와 비슷하다.
    private init?(points: CGSize) {
        let pw = UInt32(points.width * 2), ph = UInt32(points.height * 2)
        let desc = CGVirtualDisplayDescriptor()
        desc.setDispatchQueue(DispatchQueue.main)
        desc.name = "deckd headless"
        desc.maxPixelsWide = pw
        desc.maxPixelsHigh = ph
        // 물리 크기는 DPI 계산에만 쓰인다. 14" 패널(약 302x196mm)에 맞춘다.
        desc.sizeInMillimeters = CGSize(width: 302, height: 196)
        desc.vendorID = 0x3456
        desc.productID = 0x4443   // "DC"
        desc.serialNum = 1
        desc.terminationHandler = { _, _ in log("🖥  가상 화면이 시스템에 의해 걷혔다") }
        let d = CGVirtualDisplay(descriptor: desc)
        let s = CGVirtualDisplaySettings()
        s.hiDPI = 1
        s.modes = [CGVirtualDisplayMode(width: UInt(pw), height: UInt(ph), refreshRate: 60)]
        guard d.apply(s), d.displayID != 0 else { return nil }
        display = d
    }

    /// 활성 디스플레이가 0개일 때만 만든다. 이미 화면이 있으면 nil.
    static func createIfNoDisplay(points: CGSize) -> HeadlessDisplay? {
        let before = activeDisplayIDs()
        guard before.isEmpty else { return nil }
        guard let h = HeadlessDisplay(points: points) else {
            log("❌ 가상 화면을 만들지 못했다(CGVirtualDisplay.applySettings 실패)")
            return nil
        }
        log("🖥  활성 화면이 없다(덮개 닫힘·모니터 없음) → 가상 화면 \(Int(points.width))x\(Int(points.height))pt 생성 (id \(h.id))")
        return h
    }

    /// 시스템 목록에 실제로 나타날 때까지 기다린다(보통 1초 안).
    func waitUntilActive(timeout: TimeInterval = 4) async -> Bool {
        let until = Date().addingTimeInterval(timeout)
        while Date() < until {
            if activeDisplayIDs().contains(id) { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return activeDisplayIDs().contains(id)
    }

    /// 가상 화면을 HiDPI(2배) 모드로 맞춘다. 기본으로는 1배 모드가 잡혀 글자가 흐리다.
    /// 대상은 **이 객체가 만든 가상 화면 id 하나**뿐이다 — 실제 모니터에는 손대지 않는다.
    func applyHiDPI(points: CGSize) {
        let opts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        guard let modes = CGDisplayCopyAllDisplayModes(id, opts) as? [CGDisplayMode],
              let m = modes.first(where: { $0.width == Int(points.width) && $0.pixelWidth == Int(points.width) * 2 })
        else { log("⚠️ 가상 화면 HiDPI 모드가 목록에 없다 — 1배로 둔다"); return }
        var cfg: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&cfg) == .success else { return }
        CGConfigureDisplayWithDisplayMode(cfg, id, m, nil)
        if CGCompleteDisplayConfiguration(cfg, .forSession) != .success { CGCancelDisplayConfiguration(cfg) }
    }
}
