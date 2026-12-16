import Carbon
import Foundation

/// 맥 입력 소스(ABC·2벌식·히라가나…)를 TIS 로 **직접** 바꾼다.
///
/// 🚨 합성 ^Space 는 입력 소스 전환 단축키로 먹지 않는다(2026-10-12 실측: 두 번 보내도 ABC 그대로).
///    그래서 폰의 물리 키보드가 ^Space 를 보내면 키를 주입하지 않고 여기서 바꾼다.
enum InputSources {
    private static func selectable() -> [TISInputSource] {
        let props: [CFString: Any] = [
            kTISPropertyInputSourceIsSelectCapable: true,
            kTISPropertyInputSourceCategory: kTISCategoryKeyboardInputSource,
        ]
        return (TISCreateInputSourceList(props as CFDictionary, false)?.takeRetainedValue() as? [TISInputSource]) ?? []
    }

    static func id(_ s: TISInputSource) -> String {
        guard let v = TISGetInputSourceProperty(s, kTISPropertyInputSourceID) else { return "?" }
        return Unmanaged<CFString>.fromOpaque(v).takeUnretainedValue() as String
    }

    static func currentID() -> String { id(TISCopyCurrentKeyboardInputSource().takeRetainedValue()) }

    /// ^Space — 다음 소스로 순환(ABC → 2벌식 → 히라가나 → ABC)
    @discardableResult
    static func cycle() -> String {
        let list = selectable()
        guard !list.isEmpty else { return currentID() }
        let cur = currentID()
        let i = list.firstIndex { id($0) == cur } ?? -1
        let next = list[(i + 1) % list.count]
        TISSelectInputSource(next)
        return id(next)
    }

    /// CapsLock — 맥의 «한/영 전환»처럼 **ABC ↔ 한국어** 둘만 오간다(히라가나 등은 건너뛴다).
    /// 합성 CapsLock 은 입력 소스를 안 바꾸므로(^Space 와 같은 이유) 여기서 직접 고른다.
    @discardableResult
    static func toggleKorean() -> String {
        let list = selectable()
        let korean = list.first { id($0).hasPrefix("com.apple.inputmethod.Korean.") }
        let latin = list.first { id($0) == "com.apple.keylayout.ABC" }
            ?? list.first { id($0).hasPrefix("com.apple.keylayout.") }
        let cur = currentID()
        guard let target = cur.hasPrefix("com.apple.inputmethod.Korean") ? latin : korean else { return cur }
        TISSelectInputSource(target)
        return id(target)
    }
}
