import SwiftUI
import UIKit

struct CanvasView: UIViewRepresentable {
    let model: StudioModel
    func makeUIView(context: Context) -> CanvasUIView { CanvasUIView(model: model) }
    func updateUIView(_ view: CanvasUIView, context: Context) { view.setNavigationTouches(fingerDraws: model.fingerDraws) }
    static func dismantleUIView(_ view: CanvasUIView, coordinator: ()) { view.shutDown() }
}

/// Takes pencil, finger and trackpad input and shows the canvas.
final class CanvasUIView: UIView, UIGestureRecognizerDelegate, UIPencilInteractionDelegate {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    private let model: StudioModel
    private var link: CADisplayLink?
    /// Canvas pixels to view points.
    private var view = CGAffineTransform.identity
    private var isFitted = true
    private var lastSize = CGSize.zero
    private var shown: MTLTexture?

    private var touch: UITouch?
    private var action = Action.none
    private var builder: StrokeBuilder?
    private var strokeDirty = false
    private var lasso: [CGPoint] = []
    private var toolBeforeEraser = Tool.brush

    private let outline = CAShapeLayer()
    private let handles = CAShapeLayer()
    private let pan = UIPanGestureRecognizer()
    private let pinch = UIPinchGestureRecognizer()
    private let rotate = UIRotationGestureRecognizer()

    private enum Action {
        case none, stroke, lasso, pick
        case shape(ShapeKind, from: CGPoint, to: CGPoint)
        case moveSelection(last: CGPoint)
        case scaleSelection(anchor: CGPoint, last: CGPoint)
        case turnSelection(center: CGPoint, last: CGPoint)
    }

    init(model: StudioModel) {
        self.model = model
        super.init(frame: .zero)
        metalLayer.device = model.renderer.device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metalLayer.isOpaque = true
        metalLayer.framebufferOnly = true
        isMultipleTouchEnabled = true
        isAccessibilityElement = true
        accessibilityLabel = "Canvas"
        accessibilityTraits = .allowsDirectInteraction

        outline.fillColor = nil
        outline.strokeColor = UIColor(Theme.accent).cgColor
        outline.lineWidth = 1.5
        outline.lineDashPattern = [6, 4]
        handles.fillColor = UIColor.white.cgColor
        handles.strokeColor = UIColor(Theme.accent).cgColor
        handles.lineWidth = 2
        layer.addSublayer(outline)
        layer.addSublayer(handles)

        for g in [pan, pinch, rotate] as [UIGestureRecognizer] {
            g.delegate = self
            g.allowedTouchTypes = [UITouch.TouchType.direct, .indirectPointer].map { NSNumber(value: $0.rawValue) }
            addGestureRecognizer(g)
        }
        pan.addTarget(self, action: #selector(panned))
        pan.maximumNumberOfTouches = 2
        pan.allowedScrollTypesMask = .all
        pinch.addTarget(self, action: #selector(pinched))
        rotate.addTarget(self, action: #selector(rotated))
        for (fingers, selector) in [(2, #selector(undoTapped)), (3, #selector(redoTapped))] {
            let tap = UITapGestureRecognizer(target: self, action: selector)
            tap.numberOfTouchesRequired = fingers
            tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            tap.delegate = self
            addGestureRecognizer(tap)
        }
        let pencil = UIPencilInteraction()
        pencil.delegate = self
        addInteraction(pencil)
        setNavigationTouches(fingerDraws: model.fingerDraws)
        model.fitCanvas = { [weak self] in self?.fit() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("Created in code only") }

    func setNavigationTouches(fingerDraws: Bool) { pan.minimumNumberOfTouches = fingerDraws ? 2 : 1 }

    func shutDown() {
        link?.invalidate()
        link = nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        shutDown()
        guard window != nil else { return }
        let l = CADisplayLink(target: DisplayTarget(self), selector: #selector(DisplayTarget.tick))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }

    /// A display link keeps its target alive, so it gets this stand-in instead of the view.
    private final class DisplayTarget: NSObject {
        weak var owner: CanvasUIView?
        init(_ owner: CanvasUIView) { self.owner = owner }
        @MainActor @objc func tick() { owner?.draw() }
    }

    // MARK: Drawing the screen

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = window?.screen.scale ?? traitCollection.displayScale
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        if isFitted || lastSize == .zero {
            fit()
        } else {
            setView(view.concatenating(CGAffineTransform(translationX: (bounds.width - lastSize.width) / 2, y: (bounds.height - lastSize.height) / 2)))
        }
        lastSize = bounds.size
        model.viewDirty = true
    }

    private func draw() {
        model.tick()
        if strokeDirty, let layer = model.activeLayer {
            strokeDirty = false
            model.renderer.previewStroke(on: model.activeExposure?.drawing, layer: layer.id, paint: model.currentPaint)
            model.compositeDirty = true
        }
        guard model.compositeDirty || model.viewDirty, metalLayer.drawableSize.width > 0, metalLayer.drawableSize.height > 0 else { return }
        if model.compositeDirty || shown == nil {
            shown = model.renderer.composite(model.document, frame: model.currentFrame, activeLayer: model.activeLayerID,
                                             onion: model.isPlaying ? nil : model.onion)
        }
        model.compositeDirty = false
        model.viewDirty = false
        updateOutline()
        let s = metalLayer.contentsScale
        var options = DisplayOptions(transparent: model.document.transparentBackground)
        if !model.isPlaying {
            options.gridSpacing = model.gridSpacing
            options.symmetry = model.symmetry
        }
        model.renderer.display(shown!, in: metalLayer, transform: view.concatenating(CGAffineTransform(scaleX: s, y: s)), options: options)
    }

    private func updateOutline() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        handles.path = nil
        if let s = model.selection {
            let corners = selectionCorners(s)
            let p = CGMutablePath()
            p.addLines(between: corners)
            p.closeSubpath()
            let knob = turnKnob(corners)
            p.move(to: midpoint(corners[0], corners[1]))
            p.addLine(to: knob)
            outline.path = p
            let dots = CGMutablePath()
            for c in corners + [knob] { dots.addEllipse(in: CGRect(x: c.x - 6, y: c.y - 6, width: 12, height: 12)) }
            handles.path = dots
        } else if lasso.count > 1 {
            let p = CGMutablePath()
            p.addLines(between: lasso.map { $0.applying(view) })
            outline.path = p
        } else {
            outline.path = nil
        }
    }

    /// Top-left, top-right, bottom-right, bottom-left, in view points.
    private func selectionCorners(_ s: Selection) -> [CGPoint] {
        let b = s.bounds, m = s.transform.concatenating(view)
        return [CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.maxX, y: b.maxY), CGPoint(x: b.minX, y: b.maxY)].map { $0.applying(m) }
    }
    private func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
    private func turnKnob(_ c: [CGPoint]) -> CGPoint {
        let top = midpoint(c[0], c[1]), bottom = midpoint(c[2], c[3])
        let d = max(1, hypot(top.x - bottom.x, top.y - bottom.y))
        return CGPoint(x: top.x + (top.x - bottom.x) / d * 34, y: top.y + (top.y - bottom.y) / d * 34)
    }

    // MARK: Zoom and pan

    private func setView(_ t: CGAffineTransform) {
        view = t
        model.viewDirty = true
        let percent = Int((hypot(t.a, t.b) * metalLayer.contentsScale * 100).rounded())
        // Layout can run while SwiftUI is updating, so report back afterwards.
        if model.zoomPercent != percent { DispatchQueue.main.async { [model] in model.zoomPercent = percent } }
    }

    func fit() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let w = CGFloat(model.document.width), h = CGFloat(model.document.height)
        let s = min((bounds.width - 40) / w, (bounds.height - 40) / h)
        isFitted = true
        setView(CGAffineTransform(translationX: (bounds.width - w * s) / 2, y: (bounds.height - h * s) / 2).scaledBy(x: s, y: s))
    }

    /// Applies a gesture to the selection if there is one, otherwise to the view.
    private func navigate(_ change: CGAffineTransform) {
        if model.selection != nil {
            let inCanvas = view.concatenating(change).concatenating(view.inverted())
            model.transformSelection { $0 = $0.concatenating(inCanvas) }
        } else {
            let next = view.concatenating(change)
            let scale = hypot(next.a, next.b)
            guard scale > 0.02, scale < 64 else { return }
            isFitted = false
            setView(next)
        }
    }

    private func about(_ p: CGPoint, _ t: CGAffineTransform) -> CGAffineTransform {
        CGAffineTransform(translationX: -p.x, y: -p.y).concatenating(t).concatenating(CGAffineTransform(translationX: p.x, y: p.y))
    }

    @objc private func panned(_ g: UIPanGestureRecognizer) {
        let d = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        navigate(CGAffineTransform(translationX: d.x, y: d.y))
    }
    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        guard g.state == .began || g.state == .changed else { return }
        navigate(about(g.location(in: self), CGAffineTransform(scaleX: g.scale, y: g.scale)))
        g.scale = 1
    }
    @objc private func rotated(_ g: UIRotationGestureRecognizer) {
        guard g.state == .began || g.state == .changed else { return }
        navigate(about(g.location(in: self), CGAffineTransform(rotationAngle: g.rotation)))
        g.rotation = 0
    }
    @objc private func undoTapped() { model.undo() }
    @objc private func redoTapped() { model.redo() }

    func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool {
        !(a is UITapGestureRecognizer) && !(b is UITapGestureRecognizer)
    }

    /// While the pencil is down, a resting palm must not move the canvas.
    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool { touch?.type != .pencil }

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        guard touch == nil else { return }
        if model.tool == .eraser { model.tool = toolBeforeEraser } else { toolBeforeEraser = model.tool; model.tool = .eraser }
    }

    // MARK: Pencil and finger input

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let new = touches.first(where: { $0.type == .pencil }) ?? touches.first else { return }
        if let current = touch {
            // The pencil takes over from a resting hand; a second finger means a gesture.
            if current.type == .pencil { return }
            cancelAction()
            if new.type != .pencil { return }
        }
        let isFinger = new.type == .direct
        if isFinger && (!model.fingerDraws || (event?.touches(for: self)?.count ?? 1) > 1) { return }
        model.stop()
        touch = new
        begin(at: new.preciseLocation(in: self), new)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch, touches.contains(touch) else { return }
        move(event?.coalescedTouches(for: touch) ?? [touch])
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch, touches.contains(touch) else { return }
        move(event?.coalescedTouches(for: touch) ?? [touch])
        end()
        self.touch = nil
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch, touches.contains(touch) else { return }
        cancelAction()
    }

    private func canvasPoint(_ p: CGPoint) -> CGPoint { p.applying(view.inverted()) }

    private func sample(_ t: UITouch) -> StrokeSample {
        let p = canvasPoint(t.preciseLocation(in: self))
        guard t.type == .pencil else { return StrokeSample(position: p, pressure: 0.8) }
        // A relaxed stroke reads about 1.0, so scale to leave room on both sides.
        let pressure = pow(min(1, max(0, t.force / 3)), 0.6)
        let tilt = min(1, max(0, (.pi / 4 - t.altitudeAngle) / (.pi / 6)))
        let turn = atan2(view.b, view.a)
        return StrokeSample(position: p, pressure: pressure, tilt: tilt, azimuth: t.azimuthAngle(in: self) - turn)
    }

    private func begin(at p: CGPoint, _ t: UITouch) {
        let c = canvasPoint(p)
        action = .none
        switch model.tool {
        case .brush, .eraser:
            guard model.canPaint() else { return }
            action = .stroke
            builder = StrokeBuilder(brush: model.brush, seed: UInt64.random(in: 1...UInt64.max))
            model.renderer.beginStroke()
            add(sample(t))
        case .line, .rectangle, .ellipse:
            guard model.canPaint(), let kind = model.tool.shape else { return }
            action = .shape(kind, from: c, to: c)
        case .fill:
            model.fill(at: c)
        case .eyedropper:
            action = .pick
            model.pickColor(at: c)
        case .lasso:
            if let s = model.selection {
                let corners = selectionCorners(s)
                func near(_ q: CGPoint) -> Bool { hypot(q.x - p.x, q.y - p.y) < 26 }
                if near(turnKnob(corners)) {
                    action = .turnSelection(center: canvasPoint(midpoint(corners[0], corners[2])), last: c)
                } else if let i = corners.firstIndex(where: near) {
                    action = .scaleSelection(anchor: canvasPoint(corners[(i + 2) % 4]), last: c)
                } else if s.bounds.contains(c.applying(s.transform.inverted())) {
                    action = .moveSelection(last: c)
                } else {
                    model.finishSelection()
                }
                if case .none = action {} else { return }
            }
            guard model.canPaint() else { return }
            action = .lasso
            lasso = [c]
        }
    }

    private func add(_ s: StrokeSample) {
        guard let stamps = builder?.add(s) else { return }
        send(stamps)
    }

    private func send(_ stamps: [Stamp]) {
        let w = Double(model.document.width), h = Double(model.document.height)
        model.renderer.add(stamps.flatMap { model.symmetry.mirrored($0, width: w, height: h) }, brush: model.brush)
        strokeDirty = true
    }

    private func move(_ touches: [UITouch]) {
        guard let last = touches.last else { return }
        let c = canvasPoint(last.preciseLocation(in: self))
        switch action {
        case .none: break
        case .stroke: for t in touches { add(sample(t)) }
        case .shape(let kind, let from, _):
            action = .shape(kind, from: from, to: c)
            model.renderer.beginStroke()
            send(kind.stamps(from: from, to: c, even: model.evenShapes, brush: model.brush))
        case .pick: model.pickColor(at: c)
        case .lasso:
            lasso += touches.map { canvasPoint($0.preciseLocation(in: self)) }
            model.viewDirty = true
        case .moveSelection(let from):
            action = .moveSelection(last: c)
            model.transformSelection { $0 = $0.concatenating(CGAffineTransform(translationX: c.x - from.x, y: c.y - from.y)) }
        case .scaleSelection(let anchor, let from):
            let old = hypot(from.x - anchor.x, from.y - anchor.y), new = hypot(c.x - anchor.x, c.y - anchor.y)
            guard old > 1, new > 4 else { return }
            action = .scaleSelection(anchor: anchor, last: c)
            let t = about(anchor, CGAffineTransform(scaleX: new / old, y: new / old))
            model.transformSelection { $0 = $0.concatenating(t) }
        case .turnSelection(let center, let from):
            action = .turnSelection(center: center, last: c)
            let angle = atan2(c.y - center.y, c.x - center.x) - atan2(from.y - center.y, from.x - center.x)
            let t = about(center, CGAffineTransform(rotationAngle: angle))
            model.transformSelection { $0 = $0.concatenating(t) }
        }
    }

    private func end() {
        switch action {
        case .stroke:
            if let tail = builder?.finish() { send(tail) }
            commitStroke(model.isErasing ? "Erase" : "Brush Stroke")
        case .shape(_, let from, let to):
            if hypot(to.x - from.x, to.y - from.y) > 1 { commitStroke("Shape") } else { model.renderer.endPreview(); model.canvasChanged() }
        case .lasso:
            if lasso.count > 3 {
                let p = CGMutablePath()
                p.addLines(between: lasso)
                p.closeSubpath()
                model.select(p)
            }
        default: break
        }
        reset()
    }

    private func commitStroke(_ name: String) {
        let paint = model.currentPaint
        model.paint(name) { model.renderer.commitStroke(to: $0, paint: paint) }
    }

    private func cancelAction() {
        switch action {
        case .stroke, .shape: model.renderer.endPreview()
        default: break
        }
        reset()
        touch = nil
    }

    private func reset() {
        action = .none
        builder = nil
        strokeDirty = false
        lasso = []
        model.canvasChanged()
    }
}
