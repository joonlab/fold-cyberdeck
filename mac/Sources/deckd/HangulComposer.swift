import Carbon
import Foundation

/// 두벌식 한글 조합기 — 폰 `foldlab/input/Hangul.kt` 를 옮겼다.
///
/// 🚨 왜 deckd 가 조합하나 — 맥 2벌식 입력기는 마지막 글자를 «조합 중»(marked text)으로 붙잡고 있다가
///    다음 글자·스페이스가 와야 확정한다. 터미널(Claude Code 등)은 조합 중인 글자를 받지 못해서
///    **마지막 글자가 스페이스를 쳐야 들어가고**, 그 상태로 Enter 를 치면 빠졌다(2026-10-12 사용 중 발견).
///    → 맥 입력 소스가 한국어일 때 폰 물리 키보드의 글자는 여기서 조합해 **완성 글자를 바로** 넣고,
///      글자가 바뀌면(안→않) 지우고 다시 넣는다. 앱에는 늘 확정된 글자만 들어간다.
final class HangulComposer {
    private let CHO: [Character] = Array("ㄱㄲㄴㄷㄸㄹㅁㅂㅃㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎ")
    private let JUNG: [Character] = Array("ㅏㅐㅑㅒㅓㅔㅕㅖㅗㅘㅙㅚㅛㅜㅝㅞㅟㅠㅡㅢㅣ")
    private let JONG: [Character] = Array(" ㄱㄲㄳㄴㄵㄶㄷㄹㄺㄻㄼㄽㄾㄿㅀㅁㅂㅄㅅㅆㅇㅈㅊㅋㅌㅍㅎ")
    private let VOWEL_PAIR: [Character: [Character: Character]] = [
        "ㅗ": ["ㅏ": "ㅘ", "ㅐ": "ㅙ", "ㅣ": "ㅚ"],
        "ㅜ": ["ㅓ": "ㅝ", "ㅔ": "ㅞ", "ㅣ": "ㅟ"],
        "ㅡ": ["ㅣ": "ㅢ"],
    ]
    private let JONG_PAIR: [Character: [Character: Character]] = [
        "ㄱ": ["ㅅ": "ㄳ"],
        "ㄴ": ["ㅈ": "ㄵ", "ㅎ": "ㄶ"],
        "ㄹ": ["ㄱ": "ㄺ", "ㅁ": "ㄻ", "ㅂ": "ㄼ", "ㅅ": "ㄽ", "ㅌ": "ㄾ", "ㅍ": "ㄿ", "ㅎ": "ㅀ"],
        "ㅂ": ["ㅅ": "ㅄ"],
    ]
    private lazy var JONG_SPLIT: [Character: (Character, Character)] = {
        var m: [Character: (Character, Character)] = [:]
        for (a, inner) in JONG_PAIR { for (b, c) in inner { m[c] = (a, b) } }
        return m
    }()

    private var cho: Character?
    private var jung: Character?
    private var jong: Character?

    var composing: String {
        if let c = cho, let v = jung { return String(syllable(c, v, jong)) }
        if let c = cho { return String(c) }
        if let v = jung { return String(v) }
        return ""
    }
    var hasComposing: Bool { cho != nil || jung != nil }

    private func syllable(_ c: Character, _ v: Character, _ t: Character?) -> Character {
        let ci = CHO.firstIndex(of: c)!, vi = JUNG.firstIndex(of: v)!
        let ti = t.flatMap { JONG.firstIndex(of: $0) } ?? 0
        return Character(UnicodeScalar(0xAC00 + (ci * 21 + vi) * 28 + ti)!)
    }

    private func flush() -> String { let s = composing; cho = nil; jung = nil; jong = nil; return s }
    func reset() { cho = nil; jung = nil; jong = nil }

    /// 자모 하나. 확정되어 나가는 글자를 돌려준다(조합 중인 것은 [composing]).
    func input(_ j: Character) -> String {
        var out = ""
        if !JUNG.contains(j) {
            if cho == nil && jung == nil { cho = j }
            else if cho != nil && jung == nil { out = flush(); cho = j }
            else if jong == nil {
                if let i = JONG.firstIndex(of: j), i > 0, cho != nil { jong = j } else { out = flush(); cho = j }
            } else if let m = JONG_PAIR[jong!]?[j] { jong = m }
            else { out = flush(); cho = j }
        } else {
            if jung == nil && cho == nil { jung = j }
            else if jung == nil { jung = j }
            else if jong == nil {
                if let m = VOWEL_PAIR[jung!]?[j] { jung = m } else { out = flush(); jung = j }
            } else {
                // 받침이 다음 글자의 초성으로 넘어간다 — 「한글」의 ㄴ이 「그」로
                let moving: Character
                if let sp = JONG_SPLIT[jong!] { jong = sp.0; moving = sp.1 } else { moving = jong!; jong = nil }
                out = flush(); cho = moving; jung = j
            }
        }
        return out
    }

    /// 조합 중이면 한 조각만 지우고 true.
    func backspace() -> Bool {
        if let t = jong { jong = JONG_SPLIT[t]?.0; return true }
        if let v = jung {
            jung = VOWEL_PAIR.first(where: { $0.value.values.contains(v) })?.key
            return true
        }
        if cho != nil { cho = nil; return true }
        return false
    }

    /// 맥 가상키코드 → 두벌식 자모(⇧ 면 된소리·ㅒㅖ).
    static func jamo(forKeyCode code: UInt16, shift: Bool) -> Character? {
        let lower: [UInt16: Character] = [
            0x0C: "ㅂ", 0x0D: "ㅈ", 0x0E: "ㄷ", 0x0F: "ㄱ", 0x11: "ㅅ", 0x10: "ㅛ", 0x20: "ㅕ", 0x22: "ㅑ",
            0x1F: "ㅐ", 0x23: "ㅔ", 0x00: "ㅁ", 0x01: "ㄴ", 0x02: "ㅇ", 0x03: "ㄹ", 0x05: "ㅎ", 0x04: "ㅗ",
            0x26: "ㅓ", 0x28: "ㅏ", 0x25: "ㅣ", 0x06: "ㅋ", 0x07: "ㅌ", 0x08: "ㅊ", 0x09: "ㅍ", 0x0B: "ㅠ",
            0x2D: "ㅜ", 0x2E: "ㅡ",
        ]
        let upper: [UInt16: Character] = [0x0C: "ㅃ", 0x0D: "ㅉ", 0x0E: "ㄸ", 0x0F: "ㄲ", 0x11: "ㅆ", 0x1F: "ㅒ", 0x23: "ㅖ"]
        if shift, let u = upper[code] { return u }
        return lower[code]
    }
}

/// 지금 맥 입력 소스가 한국어인가.
///
/// 🚨 처음엔 TIS 변경 «분산 알림»으로 갱신했는데 **한 번도 안 왔다** — deckd 는 `dispatchMain()` 으로
///    메인 큐만 돌리고 메인 런루프를 안 돌려서, 런루프로 배달되는 분산 알림이 묵살된다(2026-10-12).
///    → 키를 받을 때 0.25초가 지났으면 메인 큐에서 다시 읽는다(TIS 는 메인에서 부른다).
enum KoreanInputState {
    private static var korean = false
    private static var checkedAt = Date.distantPast
    private static let lock = NSLock()

    static var isKorean: Bool {
        lock.lock(); let stale = Date().timeIntervalSince(checkedAt) > 0.25; lock.unlock()
        if stale { refresh() }
        lock.lock(); defer { lock.unlock() }
        return korean
    }

    static func refresh() {
        let id = Thread.isMainThread ? InputSources.currentID() : DispatchQueue.main.sync { InputSources.currentID() }
        let k = id.hasPrefix("com.apple.inputmethod.Korean")
        lock.lock(); let changed = k != korean; korean = k; checkedAt = Date(); lock.unlock()
        if changed { log("🇰🇷 한글 조합 \(k ? "켜짐" : "꺼짐") — 입력 소스 \(id)") }
    }
}
