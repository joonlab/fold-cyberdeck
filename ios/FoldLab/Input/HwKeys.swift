import UIKit

/// iPad·iPhone 에 붙인 **하드웨어 키보드** → 맥 키 (안드로이드 input/HwKeys.kt 의 iOS 판).
///
/// 화면 키보드와 다른 규칙이다 — 진짜 맥 키보드처럼 굴린다:
/// - 글자도 키코드로 보낸다. 한글·일본어 조합은 맥 쪽(deckd HangulComposer·맥 입력기)이 한다.
/// - ^Space = 맥 입력 소스 순환(deckd 가 TIS 로 직접 바꾼다).
/// - Caps Lock = 대소문자만. 잠금 상태는 UIKey.modifierFlags(.alphaShift)로 보고 글자에 ⇧ 를 얹는다.
/// - 모디파이어는 **쥐고 뗀다**(칩처럼 토글하지 않는다).
///
/// 키는 iOS 키보드 레이아웃(characters)에 기대지 않고 **HID 자리(UIKey.keyCode)** 로 정한다.
enum HwKeys {
    struct K { let mac: UInt16; let ch: Character? }
    struct Mod { let mac: UInt16; let flag: UInt32 }

    /// HID usage(rawValue) → 맥 키
    static let keys: [Int: K] = {
        var m: [Int: K] = [:]
        let letters = Array("abcdefghijklmnopqrstuvwxyz")
        for (i, c) in letters.enumerated() { m[0x04 + i] = K(mac: MacKey.forChar(c)!.0, ch: c) }
        let digits = Array("1234567890")
        for (i, c) in digits.enumerated() { m[0x1E + i] = K(mac: MacKey.forChar(c)!.0, ch: c) }
        let sym: [(Int, Character)] = [
            (0x2D, "-"), (0x2E, "="), (0x2F, "["), (0x30, "]"), (0x31, "\\"), (0x32, "\\"),
            (0x33, ";"), (0x34, "'"), (0x35, "`"), (0x36, ","), (0x37, "."), (0x38, "/"), (0x2C, " "),
        ]
        for (u, c) in sym { m[u] = K(mac: MacKey.forChar(c)!.0, ch: c) }
        let named: [(Int, UInt16)] = [
            (0x28, MacKey.returnKey), (0x29, MacKey.escape), (0x2A, MacKey.delete), (0x2B, MacKey.tab),
            (0x4C, MacKey.forwardDelete), (0x49, MacKey.help),
            (0x4A, MacKey.home), (0x4D, MacKey.end), (0x4B, MacKey.pageUp), (0x4E, MacKey.pageDown),
            (0x4F, MacKey.right), (0x50, MacKey.left), (0x51, MacKey.down), (0x52, MacKey.up),
            (0x3A, MacKey.f1), (0x3B, MacKey.f2), (0x3C, MacKey.f3), (0x3D, MacKey.f4), (0x3E, MacKey.f5),
            (0x3F, MacKey.f6), (0x40, MacKey.f7), (0x41, MacKey.f8), (0x42, MacKey.f9), (0x43, MacKey.f10),
            (0x44, MacKey.f11), (0x45, MacKey.f12),
            // PC 키보드의 PrintScreen·ScrollLock·Pause — 맥 OS 가 PC 키보드를 붙였을 때와 같이 F13·F14·F15 로
            (0x46, MacKey.f13), (0x47, MacKey.f14), (0x48, MacKey.f15),
            (0x68, MacKey.f13), (0x69, MacKey.f14), (0x6A, MacKey.f15), (0x6B, MacKey.f16),
            (0x6C, MacKey.f17), (0x6D, MacKey.f18), (0x6E, MacKey.f19), (0x6F, MacKey.f20),
            // 숫자 패드
            (0x53, MacKey.kpClear), (0x54, MacKey.kpDivide), (0x55, MacKey.kpMultiply), (0x56, MacKey.kpMinus),
            (0x57, MacKey.kpPlus), (0x58, MacKey.kpEnter), (0x59, MacKey.kp1), (0x5A, MacKey.kp2),
            (0x5B, MacKey.kp3), (0x5C, MacKey.kp4), (0x5D, MacKey.kp5), (0x5E, MacKey.kp6), (0x5F, MacKey.kp7),
            (0x60, MacKey.kp8), (0x61, MacKey.kp9), (0x62, MacKey.kp0), (0x63, MacKey.kpDecimal), (0x67, MacKey.kpEquals),
            // JIS
            (0x89, MacKey.jisYen), (0x87, MacKey.jisUnderscore), (0x91, MacKey.jisEisu),
            (0x88, MacKey.jisKana),          // International2 = かな (LANG1 0x90 은 한/영으로 쓴다)
            // ISO 배열 Non-US \| (HID 0x64) — 자리 그대로 맥 ISO 키로. 맥이 배열에 맞게 글자를 정한다
            (0x64, MacKey.isoSection),
        ]
        for (u, k) in named { m[u] = K(mac: k, ch: nil) }
        return m
    }()

    /// 한국어 배열 키보드의 «한/영» 키(HID LANG1 0x90). 맥으로는 ^Space(입력 소스 순환)로 보낸다.
    static let langKeyUsage = 0x90

    /// 키보드의 `Command` = ⌘, `Option` = ⌥, `Control` = ^. 왼/오 를 맥에서도 갈라 보낸다.
    static let mods: [Int: Mod] = [
        0xE3: Mod(mac: MacKey.command, flag: MacFlags.command), 0xE7: Mod(mac: MacKey.rightCommand, flag: MacFlags.command),
        0xE1: Mod(mac: MacKey.shift, flag: MacFlags.shift), 0xE5: Mod(mac: MacKey.rightShift, flag: MacFlags.shift),
        0xE2: Mod(mac: MacKey.option, flag: MacFlags.option), 0xE6: Mod(mac: MacKey.rightOption, flag: MacFlags.option),
        0xE0: Mod(mac: MacKey.control, flag: MacFlags.control), 0xE4: Mod(mac: MacKey.rightControl, flag: MacFlags.control),
    ]

    static let capsLockUsage = 0x39

    /// UIKey 의 모디파이어 → 맥 CGEventFlags(⇧^⌥⌘ 만. Caps·숫자패드는 따로 다룬다)
    static func macFlags(_ f: UIKeyModifierFlags) -> UInt32 {
        var o: UInt32 = 0
        if f.contains(.shift) { o |= MacFlags.shift }
        if f.contains(.control) { o |= MacFlags.control }
        if f.contains(.alternate) { o |= MacFlags.option }
        if f.contains(.command) { o |= MacFlags.command }
        return o
    }

    private static let arrows: Set<UInt16> = [MacKey.left, MacKey.right, MacKey.up, MacKey.down]
    private static let fnKeys: Set<UInt16> = [MacKey.home, MacKey.end, MacKey.pageUp, MacKey.pageDown, MacKey.forwardDelete,
        MacKey.help, MacKey.f1, MacKey.f2, MacKey.f3, MacKey.f4, MacKey.f5, MacKey.f6,
        MacKey.f7, MacKey.f8, MacKey.f9, MacKey.f10, MacKey.f11, MacKey.f12,
        MacKey.f13, MacKey.f14, MacKey.f15, MacKey.f16, MacKey.f17, MacKey.f18, MacKey.f19, MacKey.f20]
    private static let keypad: Set<UInt16> = [MacKey.kp0, MacKey.kp1, MacKey.kp2, MacKey.kp3, MacKey.kp4, MacKey.kp5,
        MacKey.kp6, MacKey.kp7, MacKey.kp8, MacKey.kp9, MacKey.kpDecimal, MacKey.kpMultiply, MacKey.kpPlus,
        MacKey.kpClear, MacKey.kpDivide, MacKey.kpEnter, MacKey.kpMinus, MacKey.kpEquals]

    /// 진짜 맥 키보드가 그 키에 달아 보내는 플래그 — 시스템 단축키(^← 스페이스 전환 등) 판정이 이걸 본다.
    static func extraFlags(_ mac: UInt16) -> UInt32 {
        if arrows.contains(mac) { return MacFlags.fn | MacFlags.numpad }
        if fnKeys.contains(mac) { return MacFlags.fn }
        if keypad.contains(mac) { return MacFlags.numpad }
        return 0
    }

    static func isLetter(_ usage: Int) -> Bool { (0x04...0x1D).contains(usage) }
}
