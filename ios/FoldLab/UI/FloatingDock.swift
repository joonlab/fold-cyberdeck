import SwiftUI

/// 가로용 플로팅 입력 독(안드로이드 ui/FloatingDock.kt). 가로로 돌리는 건 «크게 보겠다»는 뜻 — 기본은 안 가린다.
/// 접힘: `⌨ 입력` 손잡이 · 펼침: 손잡이(끌면 이동·탭하면 접힘) · FULL · 칩 한 줄 · 트랙패드 · 필수키 12개.
/// 🚨 화면 밖으로는 못 나간다 — 나가면 손잡이가 안 보여 되돌릴 방법이 없다. 창이 바뀌면 도로 끌어들인다.
struct FloatingDock: View {
    @ObservedObject var model: DeckModel
    @ObservedObject var stats: StatsStore
    let container: CGSize

    @State private var offset = CGSize.zero
    @State private var dragStart: CGSize?

    private let keepIn: CGFloat = 4

    /// 높이가 짧으면(560pt 미만 — iPhone 가로·폴드 커버 가로) 배치를 바꾼다. 자세 플래그가 아니라 «지금 높이».
    private var shortScreen: Bool { container.height < 560 }

    var body: some View {
        let full = model.dock == .fullKeyboard
        Group {
            switch model.dock {
            case .collapsed:
                Text("⌨ 입력").font(mono(13, .bold)).foregroundStyle(DeckColors.accent)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 22).fill(Color(hex: 0x0D1117, alpha: 0.9)))
                    .overlay(RoundedRectangle(cornerRadius: 22).stroke(DeckColors.trackballRim, lineWidth: 1))
                    .contentShape(Rectangle())
                    .onTapGesture { model.dock = .panel }
                    .accessibilityIdentifier("dock:collapsed")
                    .padding(14)
                    .fixedSize()
                    .offset(clamped(offset, size: collapsedSize))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            case .panel, .fullKeyboard:
                let size = panelSize(full: full)
                panel(full: full)
                    .padding(8)
                    .frame(width: size.width, height: size.height)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color(hex: 0x0D1117, alpha: 0.94)))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(DeckColors.trackballRim, lineWidth: 1))
                    .accessibilityIdentifier("dock:panel")
                    .padding(10)
                    .offset(full ? .zero : clamped(offset, size: CGSize(width: size.width + 20, height: size.height + 20)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: full ? .bottom : .bottomTrailing)
            }
        }
        .onChange(of: container) { _, _ in offset = clamped(offset, size: currentSize) }
    }

    private var collapsedSize: CGSize { CGSize(width: 100 + 28, height: 40 + 28) }
    private var currentSize: CGSize {
        model.dock == .collapsed ? collapsedSize : { let s = panelSize(full: false); return CGSize(width: s.width + 20, height: s.height + 20) }()
    }

    private func panelSize(full: Bool) -> CGSize {
        let w = full ? container.width - 20 : max(320, container.width * 0.42)
        let hf: CGFloat = full ? (shortScreen ? 0.80 : 0.62) : 0.60
        return CGSize(width: min(w, container.width - 20), height: container.height * hf)
    }

    /// 앵커(오른쪽 아래) 기준 오프셋을 «창 안에 남도록» 가둔다. 독이 창보다 크면 앵커 자리(0).
    private func clamped(_ o: CGSize, size: CGSize) -> CGSize {
        let loX = keepIn + size.width - container.width, hiX: CGFloat = -keepIn + 14
        let loY = keepIn + size.height - container.height, hiY: CGFloat = -keepIn + 14
        return CGSize(width: loX <= hiX ? min(max(o.width, loX), hiX) : 0,
                      height: loY <= hiY ? min(max(o.height, loY), hiY) : 0)
    }

    @ViewBuilder private func panel(full: Bool) -> some View {
        VStack(spacing: 5) {
            HStack {
                // 손잡이 — 끌면 독이 움직이고, 탭하면 접힌다
                ZStack {
                    Color.clear
                    RoundedRectangle(cornerRadius: 2).fill(DeckColors.trackballRim).frame(width: 46, height: 4)
                }
                .frame(height: 22).contentShape(Rectangle())
                .onTapGesture { model.dock = .collapsed }
                .gesture(full ? nil : DragGesture()
                    .onChanged { v in
                        let s = dragStart ?? offset; if dragStart == nil { dragStart = offset }
                        offset = clamped(CGSize(width: s.width + v.translation.width, height: s.height + v.translation.height),
                                         size: currentSize)
                    }
                    .onEnded { _ in dragStart = nil })
                .accessibilityIdentifier("dock:handle")
                ToggleChip(chip: ChipSpec(id: "full", label: full ? "작게" : "FULL", on: full), big: true) {
                    model.dock = full ? .panel : .fullKeyboard
                }
            }
            // 서버·화면 + 칩을 **한 줄**에 담고 가로로 굴린다(줄을 새로 만들면 짧은 화면에서 키보드가 짓눌린다).
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ServerTag(model: model, stats: stats, big: true)
                    if let d = model.displayName { DisplayTag(name: d, onTap: model.nextDisplay, big: true) }
                    Rectangle().fill(DeckColors.trackballRim).frame(width: 1, height: 16)
                    // zone 은 뺀다 — 세로 배치를 고르는 토글이라 가로에서는 효과가 없다.
                    ForEach(model.chips.filter { $0.id != "zone" }) { c in DeckChip(model: model, chip: c, big: true) }
                }
            }
            .frame(height: 30)
            .accessibilityIdentifier("dock:actions")

            if full {
                CyberdeckKeyboard(korean: model.korean, mods: model.mods, onKey: model.onKey)
                // 짧은 화면에서는 트랙패드 몫을 키보드에 준다 — 둘 다 넣으면 둘 다 못 쓴다.
                if !shortScreen {
                    TrackpadStrip(model: model, dictation: model.dictation, compact: true, showMic: false).frame(height: 86)
                }
            } else {
                TrackpadStrip(model: model, dictation: model.dictation)
                KeyRow(keys: KeyRows.essential, korean: model.korean, mods: model.mods, onKey: model.onKey).frame(height: 40)
            }
        }
    }
}
