import Foundation

/// 두벌식 한글 조합기 — 안드로이드 input/Hangul.kt 와 같은 오토마타.
///
/// 왜 폰에서 조합하나 — 맥 IME 상태에 기대면 «한/영이 어느 쪽인지» 원격에서 알 수 없고, 어긋나는 순간 입력이 뒤섞인다.
/// 여기서 완성 음절을 만들어 유니코드로 보내면 맥 입력 소스와 무관하게 늘 같은 결과가 나온다.
/// (물리 키보드는 다르다 — 키코드로 보내고 맥 쪽 deckd HangulComposer·맥 입력기가 조합한다.)
final class Hangul {
    private static let CHO = Array("ㄱㄲㄴㄷㄸㄹㅁㅂㅃㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎ")
    private static let JUNG = Array("ㅏㅐㅑㅒㅓㅔㅕㅖㅗㅘㅙㅚㅛㅜㅝㅞㅟㅠㅡㅢㅣ")
    private static let JONG = Array(" ㄱㄲㄳㄴㄵㄶㄷㄹㄺㄻㄼㄽㄾㄿㅀㅁㅂㅄㅅㅆㅇㅈㅊㅋㅌㅍㅎ")

    private static let vowelPair: [Character: [Character: Character]] = [
        "ㅗ": ["ㅏ": "ㅘ", "ㅐ": "ㅙ", "ㅣ": "ㅚ"],
        "ㅜ": ["ㅓ": "ㅝ", "ㅔ": "ㅞ", "ㅣ": "ㅟ"],
        "ㅡ": ["ㅣ": "ㅢ"],
    ]
    private static let jongPair: [Character: [Character: Character]] = [
        "ㄱ": ["ㅅ": "ㄳ"],
        "ㄴ": ["ㅈ": "ㄵ", "ㅎ": "ㄶ"],
        "ㄹ": ["ㄱ": "ㄺ", "ㅁ": "ㄻ", "ㅂ": "ㄼ", "ㅅ": "ㄽ", "ㅌ": "ㄾ", "ㅍ": "ㄿ", "ㅎ": "ㅀ"],
        "ㅂ": ["ㅅ": "ㅄ"],
    ]
    /// 합쳐진 받침 → (남길 받침, 초성으로 넘길 자음)
    private static let jongSplit: [Character: (Character, Character)] = {
        var m: [Character: (Character, Character)] = [:]
        for (a, inner) in jongPair { for (b, c) in inner { m[c] = (a, b) } }
        return m
    }()

    private var cho: Character?
    private var jung: Character?
    private var jong: Character?

    /// 지금 조합 중인 글자(없으면 빈 문자열).
    var composing: String {
        if let c = cho, let v = jung { return String(Self.syllable(c, v, jong)) }
        if let c = cho { return String(c) }
        if let v = jung { return String(v) }
        return ""
    }

    private static func syllable(_ c: Character, _ v: Character, _ t: Character?) -> Character {
        let ci = CHO.firstIndex(of: c)!, vi = JUNG.firstIndex(of: v)!
        let ti = t.flatMap { JONG.firstIndex(of: $0) } ?? 0
        return Character(UnicodeScalar(0xAC00 + (ci * 21 + vi) * 28 + ti)!)
    }

    private func flush() -> String { let s = composing; cho = nil; jung = nil; jong = nil; return s }

    /// 자모 하나를 넣는다. 확정되어 나가는 문자열을 돌려준다(없으면 "").
    func input(_ jamo: Character) -> String {
        let isVowel = Self.JUNG.contains(jamo)
        var out = ""
        if !isVowel {
            if cho == nil && jung == nil { cho = jamo }
            else if cho != nil && jung == nil { out = flush(); cho = jamo }
            else if jong == nil {
                if let i = Self.JONG.firstIndex(of: jamo), i > 0, cho != nil { jong = jamo }
                else { out = flush(); cho = jamo }
            } else {
                if let merged = Self.jongPair[jong!]?[jamo] { jong = merged }
                else { out = flush(); cho = jamo }
            }
        } else {
            if jung == nil && cho == nil { jung = jamo }
            else if jung == nil { jung = jamo }
            else if jong == nil {
                if let merged = Self.vowelPair[jung!]?[jamo] { jung = merged }
                else { out = flush(); jung = jamo }
            } else {
                // 받침이 다음 글자의 초성으로 넘어간다 — 「한글」의 ㄴ이 「그」로 가는 그 동작
                let moving: Character
                if let split = Self.jongSplit[jong!] { jong = split.0; moving = split.1 }
                else { moving = jong!; jong = nil }
                out = flush()
                cho = moving; jung = jamo
            }
        }
        return out
    }

    /// 백스페이스. 조합 중이면 한 조각만 지우고 true, 조합이 없으면 false(맥으로 Delete 를 보낼 것).
    @discardableResult
    func backspace() -> Bool {
        if let t = jong { jong = Self.jongSplit[t]?.0 }
        else if let v = jung {
            jung = Self.vowelPair.first(where: { $0.value.values.contains(v) })?.key
        } else if cho != nil { cho = nil }
        else { return false }
        return true
    }

    /// 조합 중인 것을 확정해 내보낸다.
    @discardableResult
    func finish() -> String { flush() }

    var hasComposing: Bool { cho != nil || jung != nil }

    /// 두벌식 자판: 영문 키 → 자모. 대문자(Shift)는 된소리·겹모음.
    private static let lower: [Character: Character] = [
        "q": "ㅂ", "w": "ㅈ", "e": "ㄷ", "r": "ㄱ", "t": "ㅅ",
        "y": "ㅛ", "u": "ㅕ", "i": "ㅑ", "o": "ㅐ", "p": "ㅔ",
        "a": "ㅁ", "s": "ㄴ", "d": "ㅇ", "f": "ㄹ", "g": "ㅎ",
        "h": "ㅗ", "j": "ㅓ", "k": "ㅏ", "l": "ㅣ",
        "z": "ㅋ", "x": "ㅌ", "c": "ㅊ", "v": "ㅍ",
        "b": "ㅠ", "n": "ㅜ", "m": "ㅡ",
    ]
    private static let upper: [Character: Character] = [
        "Q": "ㅃ", "W": "ㅉ", "E": "ㄸ", "R": "ㄲ", "T": "ㅆ", "O": "ㅒ", "P": "ㅖ",
    ]
    /// 영문 키 문자를 자모로. 한글 자판에 없는 키면 nil.
    static func jamoFor(_ c: Character) -> Character? { upper[c] ?? lower[Character(c.lowercased())] }
}
