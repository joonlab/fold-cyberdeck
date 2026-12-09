import Foundation

// ─────────────────────────────────────────────────────────────────────────────
// 클라 쪽 와이어 코드. Protocol.swift 는 deckd 의 Sources/deckd/Protocol.swift 를 **그대로 복사**한 것이고
// (한 글자도 고치지 않는다 — 고칠 일이 생기면 deckd 쪽을 고치고 다시 복사한다),
// 여기에는 폰(안드로이드 Protocol.kt)에만 있던 것을 같은 바이트 형식으로 옮겼다:
//   InputBatch(인코더) · DisplayList.decode · InputGolden · MacFlags
// 대조: FoldLabTests/ProtocolGoldenTests 가 deckd 의 골든·디코더와 맞춘다.
// ─────────────────────────────────────────────────────────────────────────────

/// macOS CGEventFlags
enum MacFlags {
    static let shift: UInt32   = 0x0002_0000
    static let control: UInt32 = 0x0004_0000
    static let option: UInt32  = 0x0008_0000
    static let command: UInt32 = 0x0010_0000
    /// CGEventFlags.maskNumericPad — 맥 방향키 이벤트에 늘 붙는다
    static let numpad: UInt32  = 0x0020_0000
    static let fn: UInt32      = 0x0080_0000
    static let clickMask: UInt32 = shift | control | option | command
}

extension Proto {
    /// 한 번의 NACK 에 담을 조각 번호 수 상한. 본문이 maxBody 를 넘으면 안 된다.
    static let nackMax = 128
}

/// 입력 이벤트를 하나의 INPUT 패킷 본문으로 모은다(Protocol.kt InputBatch 와 바이트 단위로 같다).
struct InputBatch {
    private var w = ByteWriter()
    private(set) var count = 0
    /// 이 배치가 «누른» 버튼 비트마스크
    private(set) var maskSet: UInt8 = 0
    /// 이 배치가 «뗀» 버튼 비트마스크
    private(set) var maskClear: UInt8 = 0

    private static func clamp16(_ v: Int) -> Int16 { Int16(max(-32768, min(32767, v))) }

    @discardableResult
    mutating func key(_ down: Bool, _ code: UInt16, _ flags: UInt32) -> InputBatch {
        w.u8(down ? InputKind.keyDown.rawValue : InputKind.keyUp.rawValue)
        w.u16(code); w.u32(flags); count += 1
        return self
    }
    @discardableResult
    mutating func moveRel(_ dx: Int, _ dy: Int) -> InputBatch {
        w.u8(InputKind.mouseMoveRel.rawValue); w.i16(Self.clamp16(dx)); w.i16(Self.clamp16(dy)); count += 1
        return self
    }
    @discardableResult
    mutating func moveAbs(_ x: Int, _ y: Int) -> InputBatch {
        w.u8(InputKind.mouseMoveAbs.rawValue)
        w.u16(UInt16(max(0, min(65535, x)))); w.u16(UInt16(max(0, min(65535, y)))); count += 1
        return self
    }
    /// flags 가 0 이면 옛 인코딩(5/6) 그대로 — 모디파이어 없는 클릭은 옛 deckd 와도 호환된다.
    @discardableResult
    mutating func mouse(_ down: Bool, _ button: UInt8, _ flags: UInt32 = 0) -> InputBatch {
        if flags == 0 {
            w.u8(down ? InputKind.mouseDown.rawValue : InputKind.mouseUp.rawValue); w.u8(button)
        } else {
            w.u8(down ? InputKind.mouseDownMods.rawValue : InputKind.mouseUpMods.rawValue); w.u8(button); w.u32(flags)
        }
        count += 1
        let bit = UInt8(1) << button
        if down { maskSet |= bit; maskClear &= ~bit } else { maskClear |= bit; maskSet &= ~bit }
        return self
    }
    @discardableResult
    mutating func scroll(_ dy: Int, _ dx: Int) -> InputBatch {
        w.u8(InputKind.scroll.rawValue); w.i16(Self.clamp16(dy)); w.i16(Self.clamp16(dx)); count += 1
        return self
    }
    @discardableResult
    mutating func text(_ s: String) -> InputBatch {
        let b = Data(s.utf8)
        w.u8(InputKind.text.rawValue); w.u16(UInt16(min(b.count, 65535))); w.bytes(b); count += 1
        return self
    }

    var isEmpty: Bool { count == 0 }
    var byteCount: Int { 1 + w.data.count }

    func toBytes() -> Data {
        var out = Data([UInt8(truncatingIfNeeded: count)])
        out.append(w.data)
        return out
    }
}

/// INPUT 골든 — 폰이 인코딩한 배치를 deckd 가 같은 뜻으로 푸는가(Protocol.kt InputGolden 과 같은 값).
enum InputGolden {
    static let hex = "0704006400c8090000100000" + "0a0000100000" + "090000820000" + "0a0000820000" + "0501" + "0601"
    static let decoded = "abs(100,200) btn↓0⌘ btn↑0⌘ btn↓0⇧ btn↑0⇧ btn↓1 btn↑1"
    static func sample() -> InputBatch {
        var b = InputBatch()
        b.moveAbs(100, 200)
        b.mouse(true, 0, MacFlags.command); b.mouse(false, 0, MacFlags.command)
        b.mouse(true, 0, MacFlags.shift | MacFlags.fn); b.mouse(false, 0, MacFlags.shift | MacFlags.fn)
        b.mouse(true, 1); b.mouse(false, 1)
        return b
    }
}

/// 오디오 골든(= `deckd --print-audio-golden`, 본문 hex). golden.sh 가 deckd 출력과, FoldLabTests A01 이 Protocol.swift 인코더와 대조한다.
/// 이름은 deckd run.sh 가 Protocol.kt·DeckView 에서 찾는 `AUDIO_GOLDEN_<이름>` 과 같다.
enum AudioGoldenClient {
    static let AUDIO_GOLDEN_WELCOME = "a1b2c3d407d8051801003c0301020000bb8014"
    static let AUDIO_GOLDEN_AUDIO_MODE = "01"
    static let AUDIO_GOLDEN_AUDIO_STATE = "01030060"
    static let AUDIO_GOLDEN_AUDIO = "a1b2c3d4ffffffff00012c0001020003fcfffe0002fc01"
}

/// 맥의 디스플레이 하나. id 는 CGDirectDisplayID(u32).
struct DisplayInfo: Equatable {
    let id: UInt32
    let width: Int
    let height: Int
    let flags: UInt8
    let name: String
    var isBuiltin: Bool { flags & DisplayList.builtin != 0 }
    var isMain: Bool { flags & DisplayList.main != 0 }
    var isCurrent: Bool { flags & DisplayList.current != 0 }
    /// 칩에 쓸 짧은 이름. 내장은 «내장», 나머지는 모델명 앞부분(10글자).
    var shortLabel: String { isBuiltin ? "내장" : String(name.prefix(10)) }
}

extension DisplayList {
    /// 안드로이드 Protocol.kt 의 GOLDEN_HEX(= `deckd --print-protocol-golden`). 테스트가 deckd 의 goldenHex 와 대조한다.
    static let goldenHexAndroid = "030000000105e803d607174275696c742d696e20526574696e6120446973706c61790000a1b2078004b0000c466c6970416374696f6e3136fffffffe0348020d000deab080ec838120ed9994eba9b4"

    /// DISPLAYS 본문을 푼다. 깨진 패킷이면 nil — 반쪽 목록은 안 내보낸다.
    static func decode(_ data: Data, offset: Int, end: Int? = nil) -> [DisplayInfo]? {
        let b = [UInt8](data)
        let e = end ?? b.count
        guard offset < e, e <= b.count else { return nil }
        var i = offset
        func u8() -> Int? { guard i < e else { return nil }; defer { i += 1 }; return Int(b[i]) }
        func u16() -> Int? { guard let a = u8(), let c = u8() else { return nil }; return (a << 8) | c }
        func u32() -> UInt32? { guard let a = u16(), let c = u16() else { return nil }; return UInt32(a) << 16 | UInt32(c) }
        guard let n = u8() else { return nil }
        var out: [DisplayInfo] = []
        for _ in 0..<n {
            guard let id = u32(), let w = u16(), let h = u16(), let f = u8(), let len = u8() else { return nil }
            guard i + len <= e else { return nil }
            let name = String(decoding: b[i..<(i + len)], as: UTF8.self); i += len
            out.append(DisplayInfo(id: id, width: w, height: h, flags: UInt8(f), name: name))
        }
        return out
    }
}

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
    init?(hex: String) {
        var d = Data(); var it = hex.makeIterator()
        while let a = it.next() {
            guard let b = it.next(), let v = UInt8(String([a, b]), radix: 16) else { return nil }
            d.append(v)
        }
        self = d
    }
}
