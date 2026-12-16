import SwiftUI

/// 참고한 원격 앱 영상에서 읽어낸 팔레트(안드로이드 ui/Deck.kt 와 같은 값). 색을 바꿀 일이 생기면 여기만 고친다.
enum DeckColors {
    static let bg          = Color(hex: 0x0D1117)
    static let panel       = Color(hex: 0x101216)
    static let keycap      = Color(hex: 0x3B4252)
    static let keycapDown  = Color(hex: 0x4C566A)
    static let accent      = Color(hex: 0xE5A93C)
    static let accentDown  = Color(hex: 0xF0C070)
    static let mouseBtn    = Color(hex: 0x5E81AC)
    static let text        = Color(hex: 0xECEFF4)
    static let textDim     = Color(hex: 0x8A93A5)
    static let trackball   = Color(hex: 0x232833)
    static let trackballRim = Color(hex: 0x454C5C)
    static let ok          = Color(hex: 0x7FD18B)
    static let warn        = Color(hex: 0xE5A93C)
    static let bad         = Color(hex: 0xE06C75)
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255,
                  blue: Double(hex & 0xff) / 255, opacity: alpha)
    }
}

enum KeyAction: Equatable {
    /// 문자 키. 한글 모드에서는 두벌식으로 옮겨 자모로 쓴다.
    case ch(Character)
    /// macOS 가상 키코드를 그대로 보낸다.
    case vk(UInt16)
    /// 끈적이는 모디파이어(한 번 누르면 다음 키에 적용).
    case mod(UInt32)
    case hanYeong
    /// 숫자·기호 레이어(좁은 화면용 10열 키보드에서만).
    case numLayer
}

/// 키 하나. weight 는 그 행 안에서의 상대 폭. label 은 변하지 않는 식별자로도 쓴다(화면 각인은 ⇧·한영을 따라 바뀐다).
struct KeyDef: Identifiable, Equatable {
    let label: String
    var weight: CGFloat = 1
    let action: KeyAction
    var accent = false
    var id: String { label }
}

enum KeyRows {
    private static func ch(_ c: Character, _ w: CGFloat = 1) -> KeyDef { KeyDef(label: c.uppercased(), weight: w, action: .ch(c)) }

    // 🚨 Option 키는 `alt` 가 아니다 — 맥에는 Alt 키가 없다. 맥 표기의 글자 `opt` 를 쓴다(세 군데 같게).
    static let row1: [KeyDef] = [KeyDef(label: "ESC", weight: 1.0, action: .vk(MacKey.escape), accent: true), ch("`")]
        + "1234567890-=".map { ch($0) }
        + [KeyDef(label: "⌫", weight: 1.25, action: .vk(MacKey.delete))]
    static let row2: [KeyDef] = "qwertyuiop[]\\".map { ch($0) }
    static let row3: [KeyDef] = [KeyDef(label: "한/영", weight: 1.3, action: .hanYeong, accent: true)]
        + "asdfghjkl;'".map { ch($0) }
        + [KeyDef(label: "↵", weight: 1.4, action: .vk(MacKey.returnKey))]
    /// 4행 — 방향키는 뺀다(역T자로 오른쪽에 세운다).
    static let row4: [KeyDef] = [KeyDef(label: "⇧", weight: 1.5, action: .mod(MacFlags.shift))] + "zxcvbnm,./".map { ch($0) }
    static let row5: [KeyDef] = [
        KeyDef(label: "^", action: .mod(MacFlags.control), accent: true),
        KeyDef(label: "opt", action: .mod(MacFlags.option), accent: true),
        KeyDef(label: "⌘", action: .mod(MacFlags.command), accent: true),
        KeyDef(label: "space", weight: 7.5, action: .ch(" "), accent: true),
        KeyDef(label: "tab", action: .vk(MacKey.tab)),
    ]
    /// 4·5행 좌측 합계 폭 — row4·row5 의 가중치 합이 정확히 이 값이어야 역T자가 맞는다.
    static let leftW: CGFloat = 11.5

    /// 플로팅 독에 넣을 최소 구성.
    static let essential: [KeyDef] = [
        KeyDef(label: "ESC", weight: 1.3, action: .vk(MacKey.escape), accent: true),
        KeyDef(label: "tab", weight: 1.1, action: .vk(MacKey.tab)),
        KeyDef(label: "^", action: .mod(MacFlags.control), accent: true),
        KeyDef(label: "opt", action: .mod(MacFlags.option), accent: true),
        KeyDef(label: "⌘", action: .mod(MacFlags.command), accent: true),
        KeyDef(label: "한/영", weight: 1.4, action: .hanYeong, accent: true),
        KeyDef(label: "↵", weight: 1.4, action: .vk(MacKey.returnKey)),
        KeyDef(label: "⌫", weight: 1.2, action: .vk(MacKey.delete)),
        KeyDef(label: "←", action: .vk(MacKey.left)),
        KeyDef(label: "↑", action: .vk(MacKey.up)),
        KeyDef(label: "↓", action: .vk(MacKey.down)),
        KeyDef(label: "→", action: .vk(MacKey.right)),
    ]

    // ── 좁은 화면(폴드 접힘 커버 · iPhone 세로 · iPad Split View) 전용 10열
    static let cRow1: [KeyDef] = "qwertyuiop".map { ch($0) }
    static let cRow2: [KeyDef] = "asdfghjkl".map { ch($0) } + [KeyDef(label: "⌫", action: .vk(MacKey.delete))]
    static let cRow3: [KeyDef] = [KeyDef(label: "⇧", action: .mod(MacFlags.shift))] + "zxcvbnm,.".map { ch($0) }
    static let cNum1: [KeyDef] = "1234567890".map { ch($0) }
    static let cNum2: [KeyDef] = "-=[]\\;'`/".map { ch($0) } + [KeyDef(label: "⌫", action: .vk(MacKey.delete))]
    static let cNum3: [KeyDef] = [KeyDef(label: "⇧", action: .mod(MacFlags.shift))] + "~!?:\"<>()".map { ch($0) }
    static func cRow4(_ numLayer: Bool) -> [KeyDef] { [
        KeyDef(label: numLayer ? "ABC" : "123", weight: 1.1, action: .numLayer, accent: numLayer),
        KeyDef(label: "한/영", weight: 1.4, action: .hanYeong, accent: true),
        KeyDef(label: "^", action: .mod(MacFlags.control), accent: true),
        KeyDef(label: "opt", action: .mod(MacFlags.option), accent: true),
        KeyDef(label: "⌘", action: .mod(MacFlags.command), accent: true),
    ] }
    static let cRow5: [KeyDef] = [
        KeyDef(label: "ESC", weight: 1.2, action: .vk(MacKey.escape), accent: true),
        KeyDef(label: "tab", weight: 1.1, action: .vk(MacKey.tab)),
        KeyDef(label: "space", weight: 2.2, action: .ch(" "), accent: true),
        KeyDef(label: "↵", weight: 1.3, action: .vk(MacKey.returnKey)),
    ]
    static let cLeftW: CGFloat = 5.8

    static let arrowUp = KeyDef(label: "↑", action: .vk(MacKey.up))
    static let arrowLeft = KeyDef(label: "←", action: .vk(MacKey.left))
    static let arrowDown = KeyDef(label: "↓", action: .vk(MacKey.down))
    static let arrowRight = KeyDef(label: "→", action: .vk(MacKey.right))
    /// 역T자 위 두 칸 — 맥에서 Home/End 는 «줄»이 아니라 문서 처음/끝이다(줄은 ⌘←·⌘→).
    static let keyHome = KeyDef(label: "Home", action: .vk(MacKey.home))
    static let keyEnd = KeyDef(label: "End", action: .vk(MacKey.end))
}

/// 칩 하나 — id 는 고정, label 만 상태를 따른다(둘을 겸하면 라벨이 바뀌는 칩이 자기 식별자를 잃는다).
struct ChipSpec: Identifiable, Equatable {
    let id: String
    let label: String
    var on = false
}

let deckMono = Font.system(.body, design: .monospaced)
func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight, design: .monospaced) }
