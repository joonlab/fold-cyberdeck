import Foundation

/// macOS 가상 키코드(Carbon kVK_*) — 안드로이드 input/MacKeyCodes.kt 와 같은 표.
/// 물리 키 위치를 가리키는 값이라 맥 쪽 키보드 레이아웃이 무엇이든 «그 자리의 키»가 눌린다.
enum MacKey {
    static let A: UInt16 = 0x00, S: UInt16 = 0x01, D: UInt16 = 0x02, F: UInt16 = 0x03
    static let H: UInt16 = 0x04, G: UInt16 = 0x05, Z: UInt16 = 0x06, X: UInt16 = 0x07
    static let C: UInt16 = 0x08, V: UInt16 = 0x09, B: UInt16 = 0x0B, Q: UInt16 = 0x0C
    static let W: UInt16 = 0x0D, E: UInt16 = 0x0E, R: UInt16 = 0x0F, Y: UInt16 = 0x10
    static let T: UInt16 = 0x11, O: UInt16 = 0x1F, U: UInt16 = 0x20, I: UInt16 = 0x22
    static let P: UInt16 = 0x23, L: UInt16 = 0x25, J: UInt16 = 0x26, K: UInt16 = 0x28
    static let N: UInt16 = 0x2D, M: UInt16 = 0x2E

    static let n1: UInt16 = 0x12, n2: UInt16 = 0x13, n3: UInt16 = 0x14, n4: UInt16 = 0x15
    static let n6: UInt16 = 0x16, n5: UInt16 = 0x17, n9: UInt16 = 0x19, n7: UInt16 = 0x1A
    static let n8: UInt16 = 0x1C, n0: UInt16 = 0x1D

    static let equal: UInt16 = 0x18, minus: UInt16 = 0x1B
    static let rbracket: UInt16 = 0x1E, lbracket: UInt16 = 0x21
    static let quote: UInt16 = 0x27, semicolon: UInt16 = 0x29, backslash: UInt16 = 0x2A
    static let comma: UInt16 = 0x2B, slash: UInt16 = 0x2C, period: UInt16 = 0x2F
    static let grave: UInt16 = 0x32

    static let returnKey: UInt16 = 0x24, tab: UInt16 = 0x30, space: UInt16 = 0x31
    static let delete: UInt16 = 0x33, escape: UInt16 = 0x35
    static let forwardDelete: UInt16 = 0x75
    static let home: UInt16 = 0x73, end: UInt16 = 0x77
    static let pageUp: UInt16 = 0x74, pageDown: UInt16 = 0x79
    static let help: UInt16 = 0x72

    static let left: UInt16 = 0x7B, right: UInt16 = 0x7C, down: UInt16 = 0x7D, up: UInt16 = 0x7E

    static let f1: UInt16 = 0x7A, f2: UInt16 = 0x78, f3: UInt16 = 0x63, f4: UInt16 = 0x76
    static let f5: UInt16 = 0x60, f6: UInt16 = 0x61, f7: UInt16 = 0x62, f8: UInt16 = 0x64
    static let f9: UInt16 = 0x65, f10: UInt16 = 0x6D, f11: UInt16 = 0x67, f12: UInt16 = 0x6F
    static let f13: UInt16 = 0x69, f14: UInt16 = 0x6B, f15: UInt16 = 0x71, f16: UInt16 = 0x6A
    static let f17: UInt16 = 0x40, f18: UInt16 = 0x4F, f19: UInt16 = 0x50, f20: UInt16 = 0x5A

    // 숫자 패드
    static let kp0: UInt16 = 0x52, kp1: UInt16 = 0x53, kp2: UInt16 = 0x54, kp3: UInt16 = 0x55, kp4: UInt16 = 0x56
    static let kp5: UInt16 = 0x57, kp6: UInt16 = 0x58, kp7: UInt16 = 0x59, kp8: UInt16 = 0x5B, kp9: UInt16 = 0x5C
    static let kpDecimal: UInt16 = 0x41, kpMultiply: UInt16 = 0x43, kpPlus: UInt16 = 0x45, kpClear: UInt16 = 0x47
    static let kpDivide: UInt16 = 0x4B, kpEnter: UInt16 = 0x4C, kpMinus: UInt16 = 0x4E, kpEquals: UInt16 = 0x51

    // JIS
    static let jisYen: UInt16 = 0x5D, jisUnderscore: UInt16 = 0x5E, jisEisu: UInt16 = 0x66, jisKana: UInt16 = 0x68
    /// ISO 배열의 왼쪽 ⇧ 옆 키(영국·독일 등 `\|`·`<>`, 맥 키보드에선 숫자 1 왼쪽 `§`) = kVK_ISO_Section
    static let isoSection: UInt16 = 0x0A

    // 모디파이어
    static let command: UInt16 = 0x37, rightCommand: UInt16 = 0x36
    static let shift: UInt16 = 0x38, rightShift: UInt16 = 0x3C
    static let option: UInt16 = 0x3A, rightOption: UInt16 = 0x3D
    static let control: UInt16 = 0x3B, rightControl: UInt16 = 0x3E
    static let function: UInt16 = 0x3F

    /// 영문 소문자·숫자·기호 → (키코드, shift 필요 여부)
    private static let map: [Character: (UInt16, Bool)] = {
        var m: [Character: (UInt16, Bool)] = [:]
        let plain: [Character: UInt16] = [
            "a": A, "b": B, "c": C, "d": D, "e": E, "f": F, "g": G,
            "h": H, "i": I, "j": J, "k": K, "l": L, "m": M, "n": N,
            "o": O, "p": P, "q": Q, "r": R, "s": S, "t": T, "u": U,
            "v": V, "w": W, "x": X, "y": Y, "z": Z,
            "1": n1, "2": n2, "3": n3, "4": n4, "5": n5,
            "6": n6, "7": n7, "8": n8, "9": n9, "0": n0,
            "-": minus, "=": equal, "[": lbracket, "]": rbracket,
            "\\": backslash, ";": semicolon, "'": quote, ",": comma,
            ".": period, "/": slash, "`": grave, " ": space,
        ]
        for (c, k) in plain { m[c] = (k, false) }
        let shifted: [Character: UInt16] = [
            "!": n1, "@": n2, "#": n3, "$": n4, "%": n5, "^": n6,
            "&": n7, "*": n8, "(": n9, ")": n0,
            "_": minus, "+": equal, "{": lbracket, "}": rbracket,
            "|": backslash, ":": semicolon, "\"": quote, "<": comma,
            ">": period, "?": slash, "~": grave,
        ]
        for (c, k) in shifted { m[c] = (k, true) }
        for c in "abcdefghijklmnopqrstuvwxyz" { m[Character(c.uppercased())] = (plain[c]!, true) }
        return m
    }()

    static func forChar(_ c: Character) -> (UInt16, Bool)? { map[c] }

    /// Shift 를 누른 상태에서 그 키가 내는 «문자». 유니코드로 직접 보낼 때 쓴다.
    private static let shiftedChars: [Character: Character] = [
        "1": "!", "2": "@", "3": "#", "4": "$", "5": "%",
        "6": "^", "7": "&", "8": "*", "9": "(", "0": ")",
        "-": "_", "=": "+", "[": "{", "]": "}", "\\": "|",
        ";": ":", "'": "\"", ",": "<", ".": ">", "/": "?", "`": "~",
    ]
    static func shiftChar(_ c: Character) -> Character { shiftedChars[c] ?? Character(c.uppercased()) }
}
