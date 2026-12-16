import SwiftUI

private let gap: CGFloat = 2

/// 키캡 하나. 🚨 «지금 누르면 나올 글자»를 보여준다(⇧ 에 따라 q↔Q · 1↔! · ㅂ↔ㅃ).
/// 토글 키는 꺼짐 = 슬레이트 / 켜짐 = 머스타드로 색을 뒤집는다. 길게 누르면 연타(420ms 뒤 55ms 간격).
struct Keycap: View {
    let key: KeyDef
    let korean: Bool
    let mods: UInt32
    /// 키 높이(pt) — 글자 크기를 키 크기에 맞춘다(폴드 12sp 는 iPad 의 84pt 키에서는 너무 작다).
    var height: CGFloat = 40
    let onTap: () -> Void
    @State private var down = false
    @State private var repeater: Task<Void, Never>?

    var body: some View {
        let isToggle: Bool = { switch key.action { case .mod, .hanYeong, .numLayer: return true; default: return false } }()
        let repeatable: Bool = { switch key.action { case .ch, .vk: return true; default: return false } }()
        let sticky: Bool = { if case .mod(let f) = key.action { return mods & f != 0 }; return false }()
        let on = sticky || (korean && key.action == .hanYeong) || (key.action == .numLayer && key.accent)
        let mustard = isToggle ? on : key.accent
        let bg = mustard ? (down ? DeckColors.accentDown : DeckColors.accent) : (down ? DeckColors.keycapDown : DeckColors.keycap)
        let fg = mustard ? DeckColors.bg : DeckColors.text
        let label = capLabel
        RoundedRectangle(cornerRadius: 4).fill(bg)
            .overlay(Text(label).font(mono(fontSize(label), .medium)).foregroundStyle(fg).lineLimit(1).minimumScaleFactor(0.6))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !down else { return }
                    down = true
                    onTap()
                    if repeatable {
                        repeater = Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 420_000_000)
                            while !Task.isCancelled { onTap(); try? await Task.sleep(nanoseconds: 55_000_000) }
                        }
                    }
                }
                .onEnded { _ in down = false; repeater?.cancel(); repeater = nil })
            .onDisappear { repeater?.cancel(); repeater = nil }
            .accessibilityIdentifier("key:" + key.label)
    }

    private var capLabel: String {
        guard case .ch(let c) = key.action, key.label.count == 1 else { return key.label }
        let shift = mods & MacFlags.shift != 0
        if korean, let j = Hangul.jamoFor(shift ? Character(c.uppercased()) : c) { return String(j) }
        return String(shift ? MacKey.shiftChar(c) : c)
    }

    private func fontSize(_ l: String) -> CGFloat {
        // 폴드 기준 글자 12 / 11 / 9.5 / 8sp(1·2·3·4글자 이상)를 키 높이 비율로 — 작은 키에서는 폴드와 같고 큰 키에서는 커진다
        let base = max(15, min(26, height * 0.36))
        switch l.count { case 4...: return base * 0.66; case 3: return base * 0.78; case 2: return base * 0.9; default: return base }
    }
}

struct KeyRow: View {
    let keys: [KeyDef]
    let korean: Bool
    let mods: UInt32
    let onKey: (KeyDef) -> Void
    var body: some View {
        GeometryReader { g in
            let total = keys.reduce(0) { $0 + $1.weight }
            let unit = (g.size.width - gap * CGFloat(max(0, keys.count - 1))) / max(total, 0.001)
            HStack(spacing: gap) {
                ForEach(Array(keys.enumerated()), id: \.offset) { _, k in
                    Keycap(key: k, korean: korean, mods: mods, height: g.size.height) { onKey(k) }.frame(width: unit * k.weight)
                }
            }
        }
    }
}

/// 역T자 방향키 + Home/End (3×2). 자세가 바뀌어도 방향키 자리는 그대로여야 한다.
struct ArrowCluster: View {
    let korean: Bool
    let mods: UInt32
    let onKey: (KeyDef) -> Void
    var body: some View {
        VStack(spacing: gap) {
            KeyRow(keys: [KeyRows.keyHome, KeyRows.arrowUp, KeyRows.keyEnd], korean: korean, mods: mods, onKey: onKey)
            KeyRow(keys: [KeyRows.arrowLeft, KeyRows.arrowDown, KeyRows.arrowRight], korean: korean, mods: mods, onKey: onKey)
        }
    }
}

/// 5행 14열 사이버덱 키보드.
struct CyberdeckKeyboard: View {
    let korean: Bool
    let mods: UInt32
    let onKey: (KeyDef) -> Void
    var body: some View {
        GeometryReader { g in
            let rowH = (g.size.height - gap * 4) / 5
            VStack(spacing: gap) {
                KeyRow(keys: KeyRows.row1, korean: korean, mods: mods, onKey: onKey).frame(height: rowH)
                KeyRow(keys: KeyRows.row2, korean: korean, mods: mods, onKey: onKey).frame(height: rowH)
                KeyRow(keys: KeyRows.row3, korean: korean, mods: mods, onKey: onKey).frame(height: rowH)
                // 4·5행은 한 덩어리 — 오른쪽에 방향키를 역T자로 세운다.
                HStack(spacing: gap) {
                    let unit = (g.size.width - gap) / (KeyRows.leftW + 3)
                    VStack(spacing: gap) {
                        KeyRow(keys: KeyRows.row4, korean: korean, mods: mods, onKey: onKey)
                        KeyRow(keys: KeyRows.row5, korean: korean, mods: mods, onKey: onKey)
                    }.frame(width: unit * KeyRows.leftW)
                    ArrowCluster(korean: korean, mods: mods, onKey: onKey)
                }.frame(height: rowH * 2 + gap)
            }
        }
        .padding(.horizontal, 2).padding(.vertical, 1)
        .background(DeckColors.bg)
    }
}

/// 좁은 화면용 10열 압축 키보드(폴드 접힘 커버와 같다) — 3행 + (4·5행 덩어리 | 역T자).
struct CompactKeyboard: View {
    let korean: Bool
    let mods: UInt32
    let numLayer: Bool
    let onKey: (KeyDef) -> Void
    var body: some View {
        GeometryReader { g in
            let rowH = (g.size.height - gap * 4) / 5
            VStack(spacing: gap) {
                KeyRow(keys: numLayer ? KeyRows.cNum1 : KeyRows.cRow1, korean: korean, mods: mods, onKey: onKey).frame(height: rowH)
                KeyRow(keys: numLayer ? KeyRows.cNum2 : KeyRows.cRow2, korean: korean, mods: mods, onKey: onKey).frame(height: rowH)
                KeyRow(keys: numLayer ? KeyRows.cNum3 : KeyRows.cRow3, korean: korean, mods: mods, onKey: onKey).frame(height: rowH)
                HStack(spacing: gap) {
                    let unit = (g.size.width - gap) / (KeyRows.cLeftW + 3)
                    VStack(spacing: gap) {
                        KeyRow(keys: KeyRows.cRow4(numLayer), korean: korean, mods: mods, onKey: onKey)
                        KeyRow(keys: KeyRows.cRow5, korean: korean, mods: mods, onKey: onKey)
                    }.frame(width: unit * KeyRows.cLeftW)
                    ArrowCluster(korean: korean, mods: mods, onKey: onKey)
                }.frame(height: rowH * 2 + gap)
            }
        }
        .padding(.horizontal, 2).padding(.vertical, 1)
        .background(DeckColors.bg)
    }
}
