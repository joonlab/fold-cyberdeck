import UIKit
import AVFoundation

/// 손가락 제스처 판정 — **스트림과 트랙패드가 이 한 곳을 쓴다**(안드로이드 ui/Gestures.kt 와 같은 규칙).
/// 차이가 필요한 것은 GestureProfile 로 명시해서 가른다. 판정 엔진(GestureEngine)은 UIKit 과 떼어 둬서
/// 단위 테스트가 멀티터치를 그대로 흘려 볼 수 있다(FoldLabTests/GestureEngineTests).
enum GestureMode { case idle, cursor, scroll, zoom, mac }
enum OneFinger { case scrollUnderFinger, moveCursor }
enum TwoFinger { case zoomAndPan, latchZoomOrScroll }

/// 안드로이드 폴드8 밀도(px/dp). 커서·스크롤 양을 폴드와 같게 맞추려고 pt 이동에 곱한다.
let foldPxPerPt: CGFloat = 2.625

struct GestureProfile {
    var oneFinger: OneFinger
    var twoFinger: TwoFinger
    /// 세 손가락 판정 거리(pt). 폴드의 70px/48px 를 밀도로 나눈 값.
    var threeFingerSlop: CGFloat
    var sensitivity: CGFloat = 1
    var invertScroll = false
    var zoomLevel: CGFloat = 1
    var tapEnabled = true

    static func stream(invertScroll: Bool, zoomLevel: CGFloat, tapEnabled: Bool) -> GestureProfile {
        GestureProfile(oneFinger: .scrollUnderFinger, twoFinger: .zoomAndPan, threeFingerSlop: 70 / foldPxPerPt,
                       invertScroll: invertScroll, zoomLevel: zoomLevel, tapEnabled: tapEnabled)
    }
    static func trackpad(sensitivity: CGFloat, zoomLevel: CGFloat) -> GestureProfile {
        GestureProfile(oneFinger: .moveCursor, twoFinger: .latchZoomOrScroll, threeFingerSlop: 48 / foldPxPerPt,
                       sensitivity: sensitivity, zoomLevel: zoomLevel)
    }
}

/// 제스처가 바깥으로 내보내는 것 전부. 값은 «폴드 px» 단위(pt × 2.625)로 맞춰 내보낸다.
protocol GestureSink: AnyObject {
    func placeCursor(at: CGPoint)
    func scroll(dy: Int, dx: Int)
    func moveRel(dx: Int, dy: Int)
    /// fx,fy = 면 크기 대비 이동 «비율»
    func zoom(change: CGFloat, fx: CGFloat, fy: CGFloat)
    func macGesture(_ macKeyCode: UInt16)
    func tap(at: CGPoint)
    func mode(_ m: GestureMode)
}
extension GestureSink {
    func placeCursor(at: CGPoint) {}
    func scroll(dy: Int, dx: Int) {}
    func moveRel(dx: Int, dy: Int) {}
    func zoom(change: CGFloat, fx: CGFloat, fy: CGFloat) {}
    func macGesture(_ macKeyCode: UInt16) {}
    func tap(at: CGPoint) {}
    func mode(_ m: GestureMode) {}
}

/// 줌으로 볼 만큼 배율이 변했나. 이보다 작으면 «같이 밀기»로 본다.
private let zoomLatch: CGFloat = 0.06
/// 스크롤로 볼 만큼 같이 밀었나 — touchSlop 의 몇 배인가.
private let panLatchSlop: CGFloat = 1.5
/// 안드로이드 touchSlop(8dp)
let touchSlopPt: CGFloat = 8

/// 순수 판정 엔진 — 매 이벤트마다 «지금 눌린 손가락들의 위치»를 받는다.
final class GestureEngine {
    var profile: GestureProfile
    weak var sink: GestureSink?
    var size: CGSize = CGSize(width: 1, height: 1)

    private var prev: [Int: CGPoint] = [:]
    private var active = false
    private var maxN = 0
    private(set) var mode: GestureMode = .idle
    private var movedOne: CGFloat = 0
    private var placed = false
    private var threeAccum = CGPoint.zero
    private var threeFired = false
    private var zoomAccum: CGFloat = 1
    private var panAccum = CGPoint.zero
    private var remX: CGFloat = 0, remY: CGFloat = 0
    private var firstDown = CGPoint.zero

    init(profile: GestureProfile) { self.profile = profile }

    private func setMode(_ m: GestureMode) { if mode != m { mode = m; sink?.mode(m) } }

    /// 손가락 상태가 바뀔 때마다(내려감·움직임·떨어짐) 부른다. touches = 지금 눌려 있는 손가락(id → 위치).
    func update(_ touches: [Int: CGPoint]) {
        let n = touches.count
        if !active {
            guard n > 0 else { return }
            active = true; maxN = n; mode = .idle; movedOne = 0; placed = false
            threeAccum = .zero; threeFired = false; zoomAccum = 1; panAccum = .zero; remX = 0; remY = 0
            firstDown = touches.values.first ?? .zero
            prev = touches
            return
        }
        if n == 0 { end(); return }
        if n > maxN { maxN = n }

        // 이전·지금 둘 다 있는 손가락으로 평균 이동(pan)과 배율 변화(zoom)를 구한다(Compose calculatePan/Zoom 과 같은 정의).
        let common = touches.keys.filter { prev[$0] != nil }
        var pan = CGPoint.zero
        var zoom: CGFloat = 1
        if !common.isEmpty {
            var cx0: CGFloat = 0, cy0: CGFloat = 0, cx1: CGFloat = 0, cy1: CGFloat = 0
            for k in common { let a = prev[k]!, b = touches[k]!; cx0 += a.x; cy0 += a.y; cx1 += b.x; cy1 += b.y }
            let c = CGFloat(common.count)
            cx0 /= c; cy0 /= c; cx1 /= c; cy1 /= c
            pan = CGPoint(x: cx1 - cx0, y: cy1 - cy0)
            if common.count >= 2 {
                var d0: CGFloat = 0, d1: CGFloat = 0
                for k in common {
                    let a = prev[k]!, b = touches[k]!
                    d0 += hypot(a.x - cx0, a.y - cy0); d1 += hypot(b.x - cx1, b.y - cy1)
                }
                if d0 > 0 && d1 > 0 { zoom = d1 / d0 }
            }
        }
        prev = touches
        let cur = profile
        let w = max(1, size.width), h = max(1, size.height)

        // ── 세 손가락: 맥 제스처. 한 제스처에 한 번만 쏜다.
        if maxN >= 3 {
            setMode(.mac)
            if !threeFired {
                threeAccum.x += pan.x; threeAccum.y += pan.y
                let slop = cur.threeFingerSlop
                if abs(threeAccum.x) > slop || abs(threeAccum.y) > slop {
                    threeFired = true
                    // 맥 트랙패드와 같은 방향 — 왼쪽으로 쓸면 오른쪽 스페이스로 간다.
                    let code: UInt16 = abs(threeAccum.x) > abs(threeAccum.y)
                        ? (threeAccum.x < 0 ? MacKey.right : MacKey.left)
                        : (threeAccum.y < 0 ? MacKey.up : MacKey.down)
                    sink?.macGesture(code)
                }
            }
            return
        }

        // ── 두 손가락. 하나를 떼면 그 제스처는 멈춘다(남은 한 손가락이 줌·스크롤로 새면 화면이 튄다).
        if maxN >= 2 {
            if n < 2 { return }
            switch cur.twoFinger {
            case .zoomAndPan:
                setMode(.zoom)
                sink?.zoom(change: zoom, fx: pan.x / w, fy: pan.y / h)
            case .latchZoomOrScroll:
                if mode != .zoom && mode != .scroll {
                    // 🚨 판정은 «한 번만». 매 프레임 다시 판정하면 줌 도중 스크롤로 튀어 화면이 요동친다.
                    zoomAccum *= zoom
                    panAccum.x += pan.x; panAccum.y += pan.y
                    if abs(zoomAccum - 1) > zoomLatch { setMode(.zoom) }
                    else if hypot(panAccum.x, panAccum.y) > touchSlopPt * panLatchSlop { setMode(.scroll) }
                }
                switch mode {
                case .zoom: sink?.zoom(change: zoom, fx: pan.x / w, fy: pan.y / h)
                case .scroll:
                    remX += pan.x * foldPxPerPt; remY += pan.y * foldPxPerPt
                    let dx = Int(remX), dy = Int(remY)
                    if dx != 0 || dy != 0 { remX -= CGFloat(dx); remY -= CGFloat(dy); sink?.scroll(dy: dy, dx: dx) }
                default: break
                }
            }
            return
        }

        // ── 한 손가락. 슬롭을 넘기 전에는 아무것도 안 한다(탭이 죽는다).
        movedOne += hypot(pan.x, pan.y)
        if movedOne <= touchSlopPt { return }
        switch cur.oneFinger {
        case .scrollUnderFinger:
            setMode(.scroll)
            if !placed { placed = true; if let p = touches.values.first { sink?.placeCursor(at: p) } }
            let k = (cur.invertScroll ? -1 : 1) / cur.zoomLevel * foldPxPerPt
            remX += pan.x * k; remY += pan.y * k
            let dx = Int(remX), dy = Int(remY)
            if dx != 0 || dy != 0 { remX -= CGFloat(dx); remY -= CGFloat(dy); sink?.scroll(dy: dy, dx: dx) }
        case .moveCursor:
            setMode(.cursor)
            remX += pan.x * cur.sensitivity * foldPxPerPt; remY += pan.y * cur.sensitivity * foldPxPerPt
            let dx = Int(remX), dy = Int(remY)
            if dx != 0 || dy != 0 { remX -= CGFloat(dx); remY -= CGFloat(dy); sink?.moveRel(dx: dx, dy: dy) }
        }
    }

    /// 모든 손가락이 떨어졌다. 한 손가락·슬롭 안이면 탭 — 즉시 내보낸다(더블탭 대기 없음. 더블클릭은 deckd 가 만든다).
    private func end() {
        let wasTap = maxN == 1 && movedOne <= touchSlopPt
        active = false
        prev = [:]
        setMode(.idle)
        if wasTap && profile.tapEnabled { sink?.tap(at: firstDown) }
    }

    func cancel() { active = false; prev = [:]; setMode(.idle) }
}

/// 손가락 터치를 엔진에 흘리는 UIView. 스트림(영상 레이어)과 트랙패드가 같은 클래스를 쓴다.
class GestureSurfaceView: UIView {
    let engine: GestureEngine
    private var ids: [ObjectIdentifier: Int] = [:]
    private var nextId = 0
    private var live: [Int: CGPoint] = [:]

    init(profile: GestureProfile) {
        engine = GestureEngine(profile: profile)
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() { super.layoutSubviews(); engine.size = bounds.size }

    /// 하드웨어 포인터(트랙패드·마우스) 클릭은 손가락 판정에 넣지 않는다 — 하위 클래스가 따로 다룬다.
    func isFinger(_ t: UITouch) -> Bool { t.type == .direct || t.type == .stylus }

    private func feed(_ touches: Set<UITouch>, ended: Bool) {
        for t in touches where isFinger(t) {
            let k = ObjectIdentifier(t)
            if ids[k] == nil { ids[k] = nextId; nextId += 1 }
            let id = ids[k]!
            if ended { live[id] = nil; ids[k] = nil } else { live[id] = t.location(in: self) }
        }
        engine.update(live)
    }
    override func touchesBegan(_ t: Set<UITouch>, with e: UIEvent?) { feed(t, ended: false) }
    override func touchesMoved(_ t: Set<UITouch>, with e: UIEvent?) { feed(t, ended: false) }
    override func touchesEnded(_ t: Set<UITouch>, with e: UIEvent?) { feed(t, ended: true) }
    override func touchesCancelled(_ t: Set<UITouch>, with e: UIEvent?) {
        for x in t where isFinger(x) { let k = ObjectIdentifier(x); if let id = ids[k] { live[id] = nil }; ids[k] = nil }
        if live.isEmpty { engine.cancel() }
    }
}

/// 하드웨어 포인터 이벤트 받는 쪽(스트림만 쓴다).
protocol PointerSink: AnyObject {
    func pointerMove(at: CGPoint)
    func pointerButton(_ button: UInt8, down: Bool, at: CGPoint)
    func pointerScroll(dx: CGFloat, dy: CGFloat, at: CGPoint)
    func pointerPinch(change: CGFloat)
}

/// 맥 화면 스트림 — AVSampleBufferDisplayLayer + 손가락 제스처 + 하드웨어 포인터(호버·클릭·스크롤·핀치).
final class StreamSurfaceView: GestureSurfaceView, UIPointerInteractionDelegate {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var videoLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
    weak var pointerSink: PointerSink?
    var onLayout: ((CGSize, CGFloat) -> Void)?
    private var pointerDown: [ObjectIdentifier: UInt8] = [:]
    private var lastScroll = CGPoint.zero
    private var lastPinch: CGFloat = 1

    override init(profile: GestureProfile) {
        super.init(profile: profile)
        backgroundColor = .black
        videoLayer.videoGravity = .resizeAspect
        addInteraction(UIPointerInteraction(delegate: self))
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(onHover(_:)))
        addGestureRecognizer(hover)
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(onScroll(_:)))
        scroll.allowedScrollTypesMask = .all
        scroll.allowedTouchTypes = []          // 손가락이 아니라 트랙패드·휠 스크롤만
        addGestureRecognizer(scroll)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(onPinch(_:)))
        pinch.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        addGestureRecognizer(pinch)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?(bounds.size, window?.screen.scale ?? UIScreen.main.scale)
    }

    /// 스트림 위에서는 iPad 포인터를 숨긴다 — 맥 커서가 영상 안에 그려지므로 둘이 겹쳐 보이면 헷갈린다.
    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? { .hidden() }

    @objc private func onHover(_ g: UIHoverGestureRecognizer) {
        if g.state == .changed || g.state == .began { pointerSink?.pointerMove(at: g.location(in: self)) }
    }
    @objc private func onScroll(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        switch g.state {
        case .began: lastScroll = .zero
        case .changed:
            pointerSink?.pointerScroll(dx: t.x - lastScroll.x, dy: t.y - lastScroll.y, at: g.location(in: self))
            lastScroll = t
        default: lastScroll = .zero
        }
    }
    @objc private func onPinch(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began: lastPinch = 1
        case .changed: pointerSink?.pointerPinch(change: g.scale / lastPinch); lastPinch = g.scale
        default: lastPinch = 1
        }
    }

    // 포인터 클릭(트랙패드 누름·마우스 버튼). 오른쪽 버튼은 buttonMask 로 온다.
    override func touchesBegan(_ t: Set<UITouch>, with e: UIEvent?) {
        for x in t where x.type == .indirectPointer {
            let b: UInt8 = (e?.buttonMask.contains(.secondary) ?? false) ? 1 : 0
            pointerDown[ObjectIdentifier(x)] = b
            pointerSink?.pointerButton(b, down: true, at: x.location(in: self))
        }
        super.touchesBegan(t, with: e)
    }
    override func touchesMoved(_ t: Set<UITouch>, with e: UIEvent?) {
        for x in t where x.type == .indirectPointer { pointerSink?.pointerMove(at: x.location(in: self)) }
        super.touchesMoved(t, with: e)
    }
    override func touchesEnded(_ t: Set<UITouch>, with e: UIEvent?) {
        releasePointers(t)
        super.touchesEnded(t, with: e)
    }
    override func touchesCancelled(_ t: Set<UITouch>, with e: UIEvent?) {
        releasePointers(t)
        super.touchesCancelled(t, with: e)
    }
    private func releasePointers(_ t: Set<UITouch>) {
        for x in t where x.type == .indirectPointer {
            let b = pointerDown.removeValue(forKey: ObjectIdentifier(x)) ?? 0
            pointerSink?.pointerButton(b, down: false, at: x.location(in: self))
        }
    }
}
