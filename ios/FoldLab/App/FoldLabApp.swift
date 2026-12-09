import SwiftUI
import UIKit

@main
struct FoldLabApp: App {
    init() {
        UIApplication.shared.isIdleTimerDisabled = true   // 화면을 켜 둔다(안드로이드 FLAG_KEEP_SCREEN_ON)
    }
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

/// 하드웨어 키보드를 받는 보이지 않는 뷰. 첫 응답자가 되어 pressesBegan/Ended 로 키를 받는다.
/// 토큰 입력창(SecureField)이 떠 있으면 그쪽이 첫 응답자가 되고, 닫히면 다시 가져온다.
struct KeyCatcher: UIViewRepresentable {
    let model: DeckModel
    func makeUIView(context: Context) -> KeyCatcherView { let v = KeyCatcherView(); v.model = model; return v }
    func updateUIView(_ v: KeyCatcherView, context: Context) {
        v.model = model
        DispatchQueue.main.async { if !model.showSetup && !v.isFirstResponder { v.becomeFirstResponder() } }
    }
}

final class KeyCatcherView: UIView {
    weak var model: DeckModel?
    private var reclaim: Timer?

    override var canBecomeFirstResponder: Bool { true }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { reclaim?.invalidate(); return }
        becomeFirstResponder()
        // 팝오버·시트가 닫힌 뒤 첫 응답자를 되찾는다(가벼운 1초 점검)
        reclaim = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, let m = self.model else { return }
            MainActor.assumeIsolated {
                if !m.showSetup && !self.isFirstResponder && self.window?.rootViewController?.presentedViewController == nil {
                    self.becomeFirstResponder()
                }
            }
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var rest = Set<UIPress>()
        for p in presses {
            guard let k = p.key, let m = model else { rest.insert(p); continue }
            let handled = MainActor.assumeIsolated { m.hwKey(usage: k.keyCode.rawValue, down: true, flags: k.modifierFlags) }
            if !handled { rest.insert(p) }
        }
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var rest = Set<UIPress>()
        for p in presses {
            guard let k = p.key, let m = model else { rest.insert(p); continue }
            let handled = MainActor.assumeIsolated { m.hwKey(usage: k.keyCode.rawValue, down: false, flags: k.modifierFlags) }
            if !handled { rest.insert(p) }
        }
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }
    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if let m = model { MainActor.assumeIsolated { m.releaseHwMods() } }
        super.pressesCancelled(presses, with: event)
    }
}
