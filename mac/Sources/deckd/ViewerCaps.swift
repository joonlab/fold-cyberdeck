import AppKit
import Foundation

// ─────────────────────────────────────────────────────────────────────────────
// 뷰어 확장 (2026-12-23) — HELLO 꼬리로 «할 줄 안다»고 알린 클라에게만 켠다.
//
// HELLO 본문:   u16 vw · u16 vh · u16 dpi            ← 기존 6바이트(폴드8·옛 DeckView 는 여기까지)
//               u8 caps · u16 maxWidth               ← 추가 3바이트
//   caps: bit0 커서를 클라가 그린다 · bit1 HEVC 를 푼다 · bit2 REPORT 를 보낸다(비트레이트 자동)
//   maxWidth: 이 클라에게 보낼 스트림 가로 상한(px). 0 이면 서버 기본(--max-width).
// WELCOME 의 videoCodec: 1 = H.264, 2 = HEVC (HEVC 를 청한 클라에게만 2)
// REPORT(0x41, 클라→서버, 250ms): u16 queueMs · u16 lostPermille
// CURSOR(0x64, 서버→클라): u32 serial · u8 idx · u8 count · u16 wPt·10 · u16 hPt·10 · u16 hotX·10 · u16 hotY·10 · PNG 조각
//   CURSOR 가 커서를 영상에서 빼는 조건이다 — 모양을 못 읽으면 영상에 그대로 그린다.
// ─────────────────────────────────────────────────────────────────────────────

struct ViewerCaps: Equatable {
    static let cursor: UInt8 = 1, hevc: UInt8 = 2, report: UInt8 = 4
    /// 클라가 부르는 값을 그대로 믿지 않는다 — 4K 를 넘기지 않는다.
    static let widthLimit = 3840

    var flags: UInt8 = 0
    var maxWidth: Int = 0
    var cursor: Bool { flags & Self.cursor != 0 }
    var hevc: Bool { flags & Self.hevc != 0 }
    var report: Bool { flags & Self.report != 0 }

    /// HELLO 의 앞 6바이트를 읽고 난 자리에서. 꼬리가 없으면 «확장을 모르는 클라».
    static func decode(_ r: inout ByteReader) -> ViewerCaps {
        guard let f = r.u8(), let w = r.u16() else { return ViewerCaps() }
        return ViewerCaps(flags: f, maxWidth: min(Int(w), widthLimit))
    }
    func streamLimit(default d: Int) -> Int { maxWidth > 0 ? maxWidth : d }
}

/// 클라 REPORT 로 목표 비트레이트를 정한다. 상한은 CLI `--bitrate`(지금까지의 고정값)다 — 올리지 않고 내리기만 한다.
///
/// 신호는 «왕복 시간이 평소(최저)보다 얼마나 늘었나»와 «끝내 못 받은 조각 비율» 둘이다.
/// Wi-Fi 는 한 번씩 100ms 넘게 튄다(12-23 실측 최대 130ms) — 그래서 두 번 연속 나쁠 때만 내린다.
struct RateController {
    let ceiling: Int
    let floor: Int
    private(set) var target: Int
    private var bad = 0
    private var lastCut = -1e9, lastChange = -1e9, lastBad = -1e9
    /// 네트워크에 크게 밀렸다 — 새 프레임을 솎아 낸다.
    private(set) var congested = false

    init(ceiling: Int) {
        self.ceiling = ceiling; floor = min(ceiling, 1_500_000); target = ceiling
    }

    /// 바뀐 목표가 있으면 돌려준다. [now] 는 초.
    mutating func report(queueMs: Int, lostPermille: Int, now: Double) -> Int? {
        let isBad = queueMs > 100 || lostPermille > 50
        bad = isBad ? bad + 1 : 0
        congested = queueMs > 250 && bad >= 2
        if isBad { lastBad = now }
        if bad >= 2, now - lastCut >= 0.75 {
            lastCut = now
            return change(Int(Double(target) * (queueMs > 250 ? 0.5 : 0.7)), now)
        }
        // 3초 동안 멀쩡했으면 0.5초마다 8% 씩 되올린다
        if !isBad, queueMs < 40, now - lastBad > 3, now - lastChange >= 0.5, target < ceiling {
            return change(Int(Double(target) * 1.08), now)
        }
        return nil
    }
    private mutating func change(_ v: Int, _ now: Double) -> Int? {
        let n = max(floor, min(ceiling, v))
        guard n != target else { return nil }
        target = n; lastChange = now
        return n
    }
}

/// 지금 시스템 커서 모양을 읽어 CURSOR 본문으로 만든다. 메인 스레드에서만 쓴다(AppKit).
final class CursorWatcher {
    private var lastKey = Data()
    private(set) var serial: UInt32 = 0
    private(set) var bodies: [Data] = []

    /// 모양이 바뀌었으면 true. 읽지 못하면(커서 숨김 등) 앞 모양을 그대로 둔다.
    func poll() -> Bool {
        guard let c = NSCursor.currentSystem else { return false }
        let size = c.image.size, hot = c.hotSpot
        guard size.width > 0, size.height > 0, size.width <= 256, size.height <= 256,
              let tiff = c.image.tiffRepresentation else { return false }
        var key = tiff
        withUnsafeBytes(of: hot) { key.append(contentsOf: $0) }
        guard key != lastKey else { return false }
        guard let png = Self.png(c.image) else { return false }
        lastKey = key
        serial &+= 1
        bodies = Self.encode(serial: serial, size: size, hot: hot, png: png)
        return !bodies.isEmpty
    }

    /// 레티나에서 또렷하게 2배로 그려 PNG 하나로 만든다.
    static func png(_ image: NSImage) -> Data? {
        let w = Int((image.size.width * 2).rounded(.up)), h = Int((image.size.height * 2).rounded(.up))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        image.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    static func encode(serial: UInt32, size: CGSize, hot: CGPoint, png: Data) -> [Data] {
        let chunk = Proto.maxBody - 14
        let count = (png.count + chunk - 1) / chunk
        guard count > 0, count <= 255 else { return [] }
        func t(_ v: CGFloat) -> UInt16 { UInt16(max(0, min(65535, (v * 10).rounded()))) }
        return (0..<count).map { i in
            var w = ByteWriter()
            w.u32(serial); w.u8(UInt8(i)); w.u8(UInt8(count))
            w.u16(t(size.width)); w.u16(t(size.height)); w.u16(t(hot.x)); w.u16(t(hot.y))
            w.bytes(png.subdata(in: (i * chunk)..<min(png.count, (i + 1) * chunk)))
            return w.data
        }
    }
}

/// `deckd --selftest` — 화면·권한 없이 돌 수 있는 검사만.
func runSelfTest() {
    func check(_ ok: Bool, _ what: String) { if !ok { print("❌ \(what)"); exit(1) } }
    var w = ByteWriter(); w.u16(2800); w.u16(1800); w.u16(144)
    func caps(_ d: Data) -> ViewerCaps { var r = ByteReader(d, offset: 0); _ = r.u16(); _ = r.u16(); _ = r.u16(); return ViewerCaps.decode(&r) }
    check(caps(w.data) == ViewerCaps(), "옛 HELLO 는 확장 없음")
    check(caps(w.data).streamLimit(default: 2048) == 2048, "옛 클라의 폭 상한은 그대로")
    w.u8(7); w.u16(60000)
    check(caps(w.data) == ViewerCaps(flags: 7, maxWidth: 3840), "HELLO 꼬리")

    var c = RateController(ceiling: 16_000_000)
    check(c.report(queueMs: 130, lostPermille: 0, now: 0) == nil, "한 번 튄 것은 무시")
    check(c.report(queueMs: 5, lostPermille: 0, now: 0.25) == nil, "상한에서는 안 오른다")
    _ = c.report(queueMs: 150, lostPermille: 0, now: 1)
    check(c.report(queueMs: 150, lostPermille: 0, now: 1.25) == 11_200_000, "두 번 연속이면 30% 내린다")
    var t = 1.5
    while t < 20 { _ = c.report(queueMs: 400, lostPermille: 0, now: t); t += 0.25 }
    check(c.target == 1_500_000 && c.congested, "계속 밀리면 바닥까지")
    var ups = 0
    while t < 60 { if c.report(queueMs: 3, lostPermille: 0, now: t) != nil { ups += 1 }; t += 0.25 }
    check(c.target == 16_000_000 && !c.congested && ups > 20, "풀리면 천천히 상한까지 (\(ups)단계)")

    let png = Data((0..<3000).map { UInt8($0 & 255) })
    let b = CursorWatcher.encode(serial: 9, size: CGSize(width: 24, height: 24), hot: CGPoint(x: 4.5, y: 4), png: png)
    check(b.count == 3 && b.allSatisfy { $0.count <= Proto.maxBody } && b.reduce(0) { $0 + $1.count - 14 } == 3000, "커서 조각")
    // 신뢰 입력: 유실·중복·뒤바뀜이 섞여도 순서대로 한 번씩
    var rx = ReliableInput(), got: [UInt8] = []
    func give(_ base: UInt32, _ seq: UInt32) { got += rx.receive(stream: 5, base: base, seq: seq, body: Data([UInt8(seq)])).map { $0[$0.startIndex] } }
    for (b, s) in [(1, 1), (1, 3), (1, 3), (1, 2), (2, 1), (4, 4), (4, 6), (4, 5)] as [(UInt32, UInt32)] { give(b, s) }
    check(got == [1, 2, 3, 4, 5, 6] && rx.duplicates == 2, "신뢰 입력 순서 \(got)")
    give(9, 9); check(got.last == 9 && rx.lost == 2, "클라가 포기한 번호는 건너뛴다")
    _ = rx.receive(stream: 8, base: 1, seq: 1, body: Data([1])); check(rx.expected == 2, "새 스트림은 처음부터")
    // 어디에 치고 있나
    let web = ["AXTextArea", "AXWebArea", "AXWindow"], term = ["AXWindow", "AXApplication"]
    check(InputTarget.decide(bundle: "com.cmuxterm.app", roles: term) == .composer, "cmux 터미널")
    check(InputTarget.decide(bundle: "com.cmuxterm.app", roles: web) == .native, "cmux 브라우저")
    check(InputTarget.decide(bundle: "com.raycast.macos", roles: []) == .native, "Raycast")
    check(InputTarget.decide(bundle: "com.googlecode.iterm2", roles: []) == .composer, "포커스를 못 읽은 터미널은 예전 방식")
    RawGesture.selfTest(check)
    print("selftest ok (HELLO 확장 · 비트레이트 조절 · 커서 조각 · 신뢰 입력 · 입력 대상 · 제스처)")
}
