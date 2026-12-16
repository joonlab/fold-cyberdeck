import SwiftUI
import UIKit

/// 스트림 위 제스처를 모델로 보내는 다리(안드로이드 streamSink).
final class StreamBridge: GestureSink, PointerSink {
    weak var model: DeckModel?
    private var lastHover: CFTimeInterval = 0
    init(model: DeckModel) { self.model = model }

    @MainActor private func m() -> DeckModel? { model }

    func placeCursor(at: CGPoint) {
        MainActor.assumeIsolated { guard let m = self.model, let (x, y) = m.toStream(at) else { return }; m.send { $0.moveAbs(x, y) } }
    }
    func scroll(dy: Int, dx: Int) { MainActor.assumeIsolated { self.model?.send { $0.scroll(dy, dx) } } }
    func zoom(change: CGFloat, fx: CGFloat, fy: CGFloat) { MainActor.assumeIsolated { self.model?.applyZoom(change, fx, fy) } }
    func macGesture(_ macKeyCode: UInt16) { MainActor.assumeIsolated { self.model?.macGesture(macKeyCode) } }
    func tap(at: CGPoint) {
        MainActor.assumeIsolated {
            guard let m = self.model, let pt = m.toStream(at) else { return }
            if !m.tapClick { m.send { $0.moveAbs(pt.0, pt.1) }; return }
            m.commitComposing()
            let f = m.clickFlags
            m.send { $0.moveAbs(pt.0, pt.1); $0.mouse(true, 0, f); $0.mouse(false, 0, f) }
            if m.mods & MacFlags.shift != 0 { m.mods &= ~MacFlags.shift }
        }
    }

    // 하드웨어 포인터 — 맥 커서가 iPad 포인터를 그대로 따라간다(절대좌표).
    func pointerMove(at: CGPoint) {
        let now = CACurrentMediaTime()
        guard now - lastHover > 0.008 else { return }   // 120Hz 상한
        lastHover = now
        MainActor.assumeIsolated { guard let m = self.model, let (x, y) = m.toStream(at) else { return }; m.send { $0.moveAbs(x, y) } }
    }
    func pointerButton(_ button: UInt8, down: Bool, at: CGPoint) {
        MainActor.assumeIsolated {
            guard let m = self.model else { return }
            if down { m.commitComposing() }
            let f = m.clickFlags
            let p = m.toStream(at)
            m.send { b in if let (x, y) = p { b.moveAbs(x, y) }; b.mouse(down, button, f) }
        }
    }
    func pointerScroll(dx: CGFloat, dy: CGFloat, at: CGPoint) {
        MainActor.assumeIsolated {
            guard let m = self.model else { return }
            let k = (m.invertScroll ? -1 : 1) * foldPxPerPt
            let p = m.toStream(at)
            m.send { b in if let (x, y) = p { b.moveAbs(x, y) }; b.scroll(Int(dy * k), Int(dx * k)) }
        }
    }
    func pointerPinch(change: CGFloat) { MainActor.assumeIsolated { self.model?.applyZoom(change, 0, 0) } }
}

struct StreamView: UIViewRepresentable {
    @ObservedObject var model: DeckModel

    func makeCoordinator() -> StreamBridge { StreamBridge(model: model) }

    func makeUIView(context: Context) -> StreamSurfaceView {
        let v = StreamSurfaceView(profile: profile)
        v.engine.sink = context.coordinator
        v.pointerSink = context.coordinator
        v.accessibilityIdentifier = "stream"
        v.onLayout = { [weak model] size, scale in
            DispatchQueue.main.async { model?.streamLayout(size: size, scale: scale) }
        }
        model.client.decoder.attach(v.videoLayer)
        return v
    }
    func updateUIView(_ v: StreamSurfaceView, context: Context) { v.engine.profile = profile }
    /// 세로↔가로 전환에서 SwiftUI 는 «새 뷰 만들기 → 옛 뷰 치우기» 순서로 부를 수도 있다.
    /// 그래서 무조건 nil 로 떼지 않고, 지금 붙어 있는 레이어가 **이 뷰의 것일 때만** 뗀다.
    static func dismantleUIView(_ v: StreamSurfaceView, coordinator: StreamBridge) {
        coordinator.model?.client.decoder.detach(v.videoLayer)
    }
    private var profile: GestureProfile {
        .stream(invertScroll: model.invertScroll, zoomLevel: model.zoom, tapEnabled: model.absMode || model.tapClick)
    }
}

/// 트랙패드 면 → 모델.
final class PadBridge: GestureSink {
    weak var model: DeckModel?
    var onMode: ((GestureMode) -> Void)?
    init(model: DeckModel) { self.model = model }
    func moveRel(dx: Int, dy: Int) { MainActor.assumeIsolated { self.model?.send { $0.moveRel(dx, dy) } } }
    func scroll(dy: Int, dx: Int) { MainActor.assumeIsolated { self.model?.send { $0.scroll(dy, dx) } } }
    func zoom(change: CGFloat, fx: CGFloat, fy: CGFloat) { MainActor.assumeIsolated { self.model?.applyZoom(change, fx, fy) } }
    func macGesture(_ macKeyCode: UInt16) { MainActor.assumeIsolated { self.model?.macGesture(macKeyCode) } }
    func tap(at: CGPoint) { MainActor.assumeIsolated { self.model?.click() } }
    func mode(_ m: GestureMode) { onMode?(m) }
}

struct TrackpadSurface: UIViewRepresentable {
    @ObservedObject var model: DeckModel
    @Binding var mode: GestureMode
    func makeCoordinator() -> PadBridge { PadBridge(model: model) }
    func makeUIView(context: Context) -> GestureSurfaceView {
        let v = GestureSurfaceView(profile: .trackpad(sensitivity: model.sens, zoomLevel: model.zoom))
        v.backgroundColor = .clear
        v.engine.sink = context.coordinator
        v.accessibilityIdentifier = "trackpad"
        return v
    }
    func updateUIView(_ v: GestureSurfaceView, context: Context) {
        v.engine.profile = .trackpad(sensitivity: model.sens, zoomLevel: model.zoom)
        context.coordinator.onMode = { m in DispatchQueue.main.async { mode = m } }
    }
}

/// 노트북식 트랙패드 — 넓은 패드 + 오른쪽 마이크 띠 + 아래 L/R.
struct TrackpadStrip: View {
    @ObservedObject var model: DeckModel
    @ObservedObject var dictation: Dictation
    var compact = false
    var showMic = true
    @State private var gmode: GestureMode = .idle

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 2) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(DeckColors.trackball)
                    Canvas { ctx, size in
                        let step: CGFloat = 22 / foldPxPerPt * 2
                        let on = gmode != .idle
                        let c = (on ? DeckColors.accent : DeckColors.trackballRim).opacity(on ? 0.5 : 0.3)
                        var y = step
                        while y < size.height {
                            var x = step
                            while x < size.width { ctx.fill(Path(ellipseIn: CGRect(x: x - 0.7, y: y - 0.7, width: 1.4, height: 1.4)), with: .color(c)); x += step }
                            y += step
                        }
                    }
                    Text(label).font(mono(10, .bold))
                        .foregroundStyle((gmode != .idle ? DeckColors.accent : DeckColors.textDim).opacity(0.55))
                    TrackpadSurface(model: model, mode: $gmode)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                if showMic {
                    MicButton(on: dictation.listening, note: model.micNote) { model.toggleMic() }
                        .frame(width: compact ? 56 : 68)
                }
            }
            HStack(spacing: 2) {
                ClickButton(label: "L") { model.button(0, down: $0) }
                ClickButton(label: "R") { model.button(1, down: $0) }
            }
            .frame(height: compact ? 32 : 40)
        }
    }
    private var label: String {
        switch gmode { case .scroll: return "SCROLL"; case .zoom: return "ZOOM"; case .mac: return "GESTURE"; default: return "TRACKPAD" }
    }
}

/// 마이크 버튼 — 픽토그램은 직접 그린다(글리프·이모지는 기기·폰트마다 다르다).
struct MicButton: View {
    let on: Bool
    let note: String
    let action: () -> Void
    var body: some View {
        let fg = on ? DeckColors.bg : DeckColors.textDim
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(on ? DeckColors.accent : DeckColors.trackball)
            VStack(spacing: 3) {
                Canvas { ctx, s in
                    let w = s.width, h = s.height, capW = w * 0.40
                    ctx.fill(Path(roundedRect: CGRect(x: (w - capW) / 2, y: h * 0.05, width: capW, height: h * 0.5), cornerRadius: capW / 2), with: .color(fg))
                    let pad = w * 0.16
                    var arc = Path()
                    arc.addArc(center: CGPoint(x: w / 2, y: h * 0.56), radius: (w - pad * 2) / 2, startAngle: .degrees(0), endAngle: .degrees(180), clockwise: false)
                    ctx.stroke(arc, with: .color(fg), style: StrokeStyle(lineWidth: w * 0.09, lineCap: .round))
                    var stand = Path(); stand.move(to: CGPoint(x: w / 2, y: h * 0.78)); stand.addLine(to: CGPoint(x: w / 2, y: h * 0.93))
                    ctx.stroke(stand, with: .color(fg), style: StrokeStyle(lineWidth: w * 0.09, lineCap: .round))
                }.frame(width: 26, height: 26)
                Text(on ? (note.isEmpty ? "듣는 중" : note) : "음성").font(mono(9, .bold)).foregroundStyle(fg).lineLimit(1)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .accessibilityIdentifier("mic")
    }
}

/// L/R — 누르는 동안 눌림. 뷰가 사라져도 «떼기»는 나가야 한다(안 그러면 버튼이 눌린 채 남는다).
struct ClickButton: View {
    let label: String
    let onDown: (Bool) -> Void
    @State private var pressed = false
    var body: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(pressed ? DeckColors.accentDown : DeckColors.mouseBtn)
            .overlay(Text(label).font(mono(13, .bold)).foregroundStyle(DeckColors.bg))
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in if !pressed { pressed = true; onDown(true) } }
                .onEnded { _ in if pressed { pressed = false; onDown(false) } })
            .onDisappear { if pressed { pressed = false; onDown(false) } }
    }
}
