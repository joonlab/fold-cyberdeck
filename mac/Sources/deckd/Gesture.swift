import AppKit
import CoreGraphics
import Foundation

/// 트랙패드 제스처·위상 있는 스크롤 (2026-12-24)
///
/// 클라가 받은 CGEvent 의 숫자 필드를 그대로 싣고, 여기서 같은 종류의 이벤트를 만들어 넣는다.
///   INPUT 종류 11 raw: u8 cgType · u32 flags · u8 n · n × { u8 field · f64 }
///   cgType: 22 스크롤 · 29 제스처(확대 8 · 회전 5 · 두 번 탭 확대 22 · 쓸기 16) · 30 Dock 쓸기(미션 컨트롤·데스크탑 전환)
/// 29·30 의 필드 번호는 공개 문서가 없다. macOS 14~26 에서 쓰는 값이고 27 부터는 만드는 법이 다르다고 알려져 있다.
struct RawGesture: Equatable {
    var type: UInt8, flags: UInt32, fields: [UInt8: Double]

    /// 클라가 보낸 것이라도 정해 둔 필드만 옮긴다.
    static let allowed: [UInt8: Set<UInt8>] = [
        22: [11, 12, 88, 93, 94, 96, 97, 99, 123, 137, 177, 178],
        29: [110, 113, 114, 115, 116, 119, 132],
        30: [41, 110, 119, 120, 123, 124, 125, 126, 129, 130, 132, 134, 135, 136, 138, 139, 140, 165],
    ]
    static func decode(_ r: inout ByteReader) -> RawGesture? {
        guard let t = r.u8(), let f = r.u32(), let n = r.u8(), let ok = allowed[t] else { return nil }
        var out: [UInt8: Double] = [:]
        for _ in 0..<n {
            guard let k = r.u8(), let bits = r.u64() else { return nil }
            let v = Double(bitPattern: bits)
            guard ok.contains(k), v.isFinite else { continue }
            // 정수로 바꿔 넣을 값은 범위를 본다 — 큰 값 하나로 변환이 죽는다. 135 는 Float32 비트라 32비트까지 쓴다
            if integerFields.contains(k), abs(v) > (k == 135 ? 4_294_967_295 : 1_000_000) { return nil }
            out[k] = v
        }
        return RawGesture(type: t, flags: f, fields: out)
    }

    var phase: Int { Int(fields[type == 22 ? 99 : 132] ?? 0) }
    static let began = 1, ended = 4, cancelled = 8

    private static let integerFields: Set<UInt8> = [11, 12, 41, 88, 96, 97, 99, 110, 115, 123, 132, 134, 135, 136, 137, 138, 165]

    /// 넣을 이벤트들(순서대로).
    ///
    /// 🚨 종류 29(제스처)는 넣지 않는다. 2026-12-24 16:30 홈맥에서 만든 29 이벤트가 WindowServer 를 죽여
    ///    (SIGABRT, WSGestureEventProcessor annotate_internal 의 assert) 로그인 세션이 통째로 끝났다.
    ///    어떤 모양이 죽이는지 특정하지 못했으므로 확대·회전과 스크롤 짝을 모두 막는다. 실기에서 다시 시험하지 말 것.
    static let blocksGesture29 = true
    func events(source: CGEventSource?, forTest: Bool = false) -> [CGEvent] {
        if Self.blocksGesture29, type == 29, !forTest { return [] }
        let e: CGEvent?
        if type == 22 {
            e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: 0, wheel3: 0)
        } else {
            e = CGEvent(source: source)
            e?.setIntegerValueField(CGEventField(rawValue: 55)!, value: Int64(type))
        }
        guard let e else { return [] }
        e.flags = CGEventFlags(rawValue: UInt64(flags & 0x001E_0000))
        // 줄 단위(11·12)를 먼저 넣는다 — 뒤에 넣으면 시스템이 점 단위 값을 줄에서 다시 계산해 덮는다
        var all = fields
        // 빠진 값은 0 이다 — .pixel 이벤트의 기본값(88=1 등)이 남으면 마우스 휠이 트랙패드로 바뀐다
        if type == 22 { for k in Self.allowed[22]! where all[k] == nil { all[k] = 0 }; all[177] = nil; all[178] = nil }
        for (k, v) in all.sorted(by: { $0.key < $1.key }) {
            let f = CGEventField(rawValue: UInt32(k))!
            if Self.integerFields.contains(k), abs(v) < 9e15 { e.setIntegerValueField(f, value: Int64(v)) }
            else { e.setDoubleValueField(f, value: v) }
        }
        guard type != 29 else { return [e] }
        guard let g = CGEvent(source: source) else { return [e] }
        g.setIntegerValueField(CGEventField(rawValue: 55)!, value: 29)
        if type == 30 {                                  // Dock 쓸기에는 빈 제스처 이벤트가 짝으로 따라간다
            g.setIntegerValueField(CGEventField(rawValue: 41)!, value: Int64(fields[41] ?? 33231))
            return [e, g]
        }
        guard !Self.blocksGesture29, let p = fields[99], p != 0 else { return [e] }   // 관성 구간에는 짝이 없다
        g.setIntegerValueField(CGEventField(rawValue: 110)!, value: 6)   // 페이지 뒤로 쓸기 등이 이것을 본다
        // 실제 이벤트는 가로를 113·118, 세로를 119·139 에 싣는다. 값은 스크롤의 177·178(손가락이 움직인 양)이다 (2026-12-24 실측)
        for k in [113, 118] as [UInt32] { g.setDoubleValueField(CGEventField(rawValue: k)!, value: fields[177] ?? fields[97] ?? 0) }
        for k in [119, 139] as [UInt32] { g.setDoubleValueField(CGEventField(rawValue: k)!, value: fields[178] ?? fields[96] ?? 0) }
        g.setIntegerValueField(CGEventField(rawValue: 132)!, value: Int64(p))
        return [e, g]
    }

    static func selfTest(_ check: (Bool, String) -> Void) {
        func ns(_ g: RawGesture) -> NSEvent? { g.events(source: nil, forTest: true).first.flatMap { NSEvent(cgEvent: $0) } }
        let m = ns(RawGesture(type: 29, flags: 0, fields: [110: 8, 113: 0.25, 132: 2]))
        check(m?.type == .magnify && abs((m?.magnification ?? 0) - 0.25) < 1e-6 && m?.phase == .changed, "확대 \(String(describing: m))")
        let z = ns(RawGesture(type: 29, flags: 0, fields: [110: 22]))
        check(z?.type == .smartMagnify, "두 번 탭 확대 \(String(describing: z?.type))")
        let r = ns(RawGesture(type: 29, flags: 0, fields: [110: 5, 114: -3, 132: 1]))
        check(r?.type == .rotate && r?.rotation == -3 && r?.phase == .began, "회전 \(String(describing: r))")
        let s = ns(RawGesture(type: 22, flags: 0, fields: [11: 0, 12: -1, 88: 1, 93: 0.4, 94: -1.5, 96: 4, 97: -15, 99: 2]))
        check(s?.type == .scrollWheel && s?.hasPreciseScrollingDeltas == true && s?.scrollingDeltaX == -15 && s?.scrollingDeltaY == 4 && s?.phase == .changed,
              "스크롤 \(String(describing: s))")
        let wheel = ns(RawGesture(type: 22, flags: 0, fields: [11: 1, 93: 1, 96: 10]))
        check(wheel?.hasPreciseScrollingDeltas == false && wheel?.scrollingDeltaY == 1, "마우스 휠은 휠로 \(String(describing: wheel))")
        var big = ByteWriter(); big.u8(30); big.u32(0); big.u8(1); big.u8(132); big.u64((1e300).bitPattern)
        var br = ByteReader(big.data, offset: 0)
        check(RawGesture.decode(&br) == nil, "터무니없는 값은 버린다")
        let d = RawGesture(type: 30, flags: 0, fields: [110: 23, 123: 2, 124: 0.3, 132: 2, 135: 1_050_253_722]).events(source: nil)
        check(d.count == 2 && d[0].type.rawValue == 30 && abs(d[0].getDoubleValueField(CGEventField(rawValue: 124)!) - 0.3) < 1e-6
              && d[0].getIntegerValueField(CGEventField(rawValue: 135)!) == 1_050_253_722, "Dock 쓸기")
        var w = ByteWriter(); w.u8(29); w.u32(0); w.u8(2); w.u8(110); w.u64((8.0).bitPattern); w.u8(55); w.u64((1.0).bitPattern)
        var rd = ByteReader(w.data, offset: 0)
        check(RawGesture.decode(&rd)?.fields == [110: 8], "허용 목록 밖 필드는 버린다")
    }
}
