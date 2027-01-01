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

    let model: StudioModel
    private var link: CADisplayLink?
    /// Canvas pixels to view points.
    var view = CGAffineTransform.identity
    var isFitted = true
    private var lastSize = CGSize.zero
    private var shown: MTLTexture?

    private var touch: UITouch?
    // A stroke snapped to a clean shape; see CanvasView+Quick.swift.
    var quick: QuickHold?
    var quickPath = QuickPath()
    private var action = Action.none
    private var builder: StrokeBuilder?
    var strokeDirty = false
    // Bones being edited or posed; see CanvasView+Rig.swift.
    var rigAction = RigAction.none
    let heat = CALayer()
    let boneFill = CAShapeLayer()
    let bonePicked = CAShapeLayer()
    let bonePins = CAShapeLayer()
    var heatKey: HeatKey?
    // Vector drawing in progress; see CanvasView+Vector.swift.
    var vectorAction = VectorAction.none
    var vectorPoints: [VPoint] = []
    var vectorLift: VPoint?
    var vectorBrush: Brush?
    var vectorStart = CGPoint.zero
    var vectorEnd = CGPoint.zero
    var vectorMoved = false
    private var lasso: [CGPoint] = []
    private var toolBeforeEraser = Tool.brush
    /// How the page sat before it made room for the keyboard, and how it sat after.
    var viewBeforeTyping: (was: CGAffineTransform, now: CGAffineTransform, wasFitted: Bool)?

    private let outline = CAShapeLayer()
    private let handles = CAShapeLayer()
    private let trail = CAShapeLayer()
    private let trailDots = CAShapeLayer()
    private let trailKeys = CAShapeLayer()
    private let pivotMark = CAShapeLayer()
    private var boxCache: (drawing: UUID, tiles: Int, box: CGRect?)?
    var strokeBrush: Brush?
    /// Smudge and blur change the live picture directly, so there is nothing to preview.
    private var isSmearing = false
    private let guideLines = CAShapeLayer()
    private let guideDots = CAShapeLayer()
    /// Where the stroke began on the page, and the perspective line it settled on.
    private var guideStart: CGPoint?
    private var guideWay: PerspectiveGuide.Point?
    private let pan = UIPanGestureRecognizer()
    private let pinch = UIPinchGestureRecognizer()
    private let rotate = UIRotationGestureRecognizer()

    private enum Action {
        case none, stroke, lasso, pick
        case shape(ShapeKind, from: CGPoint, to: CGPoint)
        case moveSelection(last: CGPoint)
        case scaleSelection(anchor: CGPoint, last: CGPoint)
        case turnSelection(center: CGPoint, last: CGPoint)
        /// Points here are on the page, not in the layer.
        case movePose(last: CGPoint)
        case scalePose(center: CGPoint, last: CGPoint)
        case turnPose(center: CGPoint, last: CGPoint)
        case movePivot
        case guide(Int)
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
        setUpRigLayers()
        trail.fillColor = nil
        trail.strokeColor = UIColor(Theme.playhead).cgColor
        trail.lineWidth = 1.5
        trailDots.fillColor = UIColor(Theme.playhead).cgColor
        trailKeys.fillColor = UIColor.white.cgColor
        trailKeys.strokeColor = UIColor(Theme.playhead).cgColor
        trailKeys.lineWidth = 2
        pivotMark.fillColor = nil
        pivotMark.strokeColor = UIColor(Theme.accent).cgColor
        pivotMark.lineWidth = 2
        guideLines.fillColor = nil
        guideLines.strokeColor = UIColor(Theme.accent).withAlphaComponent(0.38).cgColor
        guideLines.lineWidth = 1
        guideDots.fillColor = UIColor(Theme.accent).cgColor
        guideDots.strokeColor = UIColor.white.cgColor
        guideDots.lineWidth = 2
        layer.addSublayer(guideLines)
        layer.addSublayer(guideDots)
        for l in [trail, trailDots, trailKeys] { layer.addSublayer(l) }
        layer.addSublayer(outline)
        layer.addSublayer(handles)
        layer.addSublayer(pivotMark)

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
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardCame), name: UIResponder.keyboardDidShowNotification, object: nil)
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
        if viewBeforeTyping != nil, model.textEdit == nil { settleAfterTyping() }
        if canQuickShape { checkForHold() }
        if model.quickEdit != nil { model.showQuickEdit() }
        if strokeDirty, isSmearing {
            strokeDirty = false
            model.compositeDirty = true
        } else if strokeDirty, model.isVector, !model.isMasking {
            strokeDirty = false
            previewVector()
            model.compositeDirty = true
        } else if strokeDirty, let layer = model.activeLayer {
            strokeDirty = false
            model.renderer.previewStroke(on: model.paintTarget, layer: layer.id, isMask: model.isMasking, paint: model.currentPaint)
            model.compositeDirty = true
        }
        guard model.compositeDirty || model.viewDirty, metalLayer.drawableSize.width > 0, metalLayer.drawableSize.height > 0 else { return }
        if model.compositeDirty || shown == nil {
            let page = model.renderer.composite(model.document, frame: model.currentFrame, activeLayer: model.activeLayerID,
                                                onion: model.isPlaying || model.looksThroughCamera ? nil : model.onion,
                                                restingRig: model.isPlaying || model.looksThroughCamera ? nil : model.restingRig, effects: model.showsEffects,
                                                editingMask: model.isMasking && !model.isPlaying && !model.looksThroughCamera ? model.activeLayerID : nil)
            let seen = model.looksThroughCamera ? model.renderer.throughCamera(page, model.document, frame: model.currentFrame) : page
            shown = model.showsEffects ? model.renderer.finish(seen, model.document, frame: model.currentFrame) : seen
        }
        model.compositeDirty = false
        model.viewDirty = false
        updateOutline()
        let s = metalLayer.contentsScale
        var options = DisplayOptions(transparent: model.document.transparentBackground)
        if !model.isPlaying && !model.looksThroughCamera {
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
        updateGuides()
        updateMotionMarks()
        if updateRigMarks() { outline.path = nil; return }
        if updateVectorMarks() { return }
        if let s = model.selection {
            let corners = selectionCorners(s)
            outline.path = boxPath(corners)
            handles.path = dotPath(corners + [turnKnob(corners)], 6)
        } else if lasso.count > 1 {
            let p = CGMutablePath()
            p.addLines(between: lasso.map { $0.applying(art) })
            outline.path = p
        } else if let corners = poseCorners() {
            outline.path = boxPath(corners)
            handles.path = dotPath(corners + [turnKnob(corners)], 6)
        } else if model.document.camera != nil, !model.looksThroughCamera {
            // The camera's frame stays faintly in view while drawing.
            outline.path = boxPath(cameraCorners(live: true), knob: false)
        } else {
            outline.path = nil
        }
    }

    private func updateGuides() {
        guideLines.path = nil
        guideDots.path = nil
        guard let g = model.document.perspective, g.isShown || model.movesGuides, !model.isPlaying, !model.looksThroughCamera else { return }
        let lines = CGMutablePath()
        for (a, b) in g.lines(width: Double(model.document.width), height: Double(model.document.height)) {
            lines.move(to: CGPoint(x: a.x, y: a.y).applying(view))
            lines.addLine(to: CGPoint(x: b.x, y: b.y).applying(view))
        }
        guideLines.path = lines
        if model.movesGuides { guideDots.path = dotPath(g.points.map { CGPoint(x: $0.x, y: $0.y).applying(view) }, 11) }
    }

    /// Keeps a stroke on the perspective line nearest to where it set off.
    private func guided(_ c: CGPoint) -> CGPoint {
        guard let g = model.document.perspective, g.isShown, g.snaps else { return c }
        let m = model.activeMatrix, page = c.applying(m)
        guard let start = guideStart else { guideStart = page; return c }
        let a = PerspectiveGuide.Point(x: start.x, y: start.y), b = PerspectiveGuide.Point(x: page.x, y: page.y)
        if guideWay == nil {
            // Wait for a clear direction before choosing a line.
            guard hypot(page.x - start.x, page.y - start.y) * hypot(view.a, view.b) > 9 else { return start.applying(m.inverted()) }
            guideWay = g.direction(from: a, toward: b)
        }
        guard let way = guideWay else { return c }
        let q = PerspectiveGuide.project(b, from: a, along: way)
        return CGPoint(x: q.x, y: q.y).applying(m.inverted())
    }

    func guided(_ s: StrokeSample) -> StrokeSample {
        var s = s
        s.position = guided(s.position)
        return s
    }

    /// The far end of a straight line, turned to fit the perspective.
    func guidedEnd(from: CGPoint, to: CGPoint) -> CGPoint {
        guideStart = from.applying(model.activeMatrix)
        guideWay = nil
        return guided(to)
    }
    var linesFollowGuides: Bool { model.document.perspective.map { $0.isShown && $0.snaps } ?? false }
    func clearGuide() {
        guideStart = nil
        guideWay = nil
    }

    func showVectorMarks(line: CGPath, dots: CGPath, arms: CGPath) {
        outline.path = line
        handles.path = dots
        pivotMark.path = arms
    }

    func boxPath(_ corners: [CGPoint], knob: Bool = true) -> CGPath {
        let p = CGMutablePath()
        p.addLines(between: corners)
        p.closeSubpath()
        if knob {
            p.move(to: midpoint(corners[0], corners[1]))
            p.addLine(to: turnKnob(corners))
        }
        return p
    }
    func dotPath(_ points: [CGPoint], _ r: CGFloat) -> CGPath {
        let p = CGMutablePath()
        for c in points { p.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)) }
        return p
    }

    // MARK: Motion handles

    private var isMoving: Bool { model.tool == .move && !model.isPlaying && !model.looksThroughCamera }

    /// The frame of the camera being edited, or of whatever the film sees.
    private func cameraCorners(live: Bool = false) -> [CGPoint] {
        let doc = model.document
        guard let c = doc.camera(live ? nil : model.chosenCamera) else { return [] }
        let own = c.matrix(at: Double(model.currentFrame), fps: doc.fps, canvasWidth: Double(doc.width), canvasHeight: Double(doc.height))
        let m = CGAffineTransform(live ? doc.viewMatrix(at: Double(model.currentFrame)) ?? own : own)
        let w = CGFloat(c.width), h = CGFloat(c.height)
        return [CGPoint.zero, CGPoint(x: w, y: 0), CGPoint(x: w, y: h), CGPoint(x: 0, y: h)].map { $0.applying(m.concatenating(view)) }
    }

    /// Corners of whatever the move tool is holding.
    private func poseCorners() -> [CGPoint]? {
        guard isMoving else { return nil }
        if case .camera = model.motionTarget { return cameraCorners() }
        func corners(_ b: CGRect) -> [CGPoint] { [CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.maxX, y: b.maxY), CGPoint(x: b.minX, y: b.maxY)].map { $0.applying(art) } }
        if let g = model.activeGroupID { return model.groupBox(g).map(corners) }
        guard let drawing = model.activeExposure?.drawing else { return nil }
        if model.isVector { boxCache = nil }
        // Finding the painted area is slow, so only repeat it when the drawing changes.
        let revision = model.renderer.revision
        if boxCache?.drawing != drawing || boxCache?.tiles != revision { boxCache = (drawing, revision, model.drawingBounds(drawing)) }
        guard let b = boxCache?.box else { return nil }
        return corners(b)
    }

    /// What a pose is measured in, to view points: the page, or the inside of a moved group for a layer in one.
    private var poseView: CGAffineTransform {
        guard case .layer = model.motionTarget, let g = model.activeLayer?.group else { return view }
        return CGAffineTransform(model.document.groupMatrix(g, at: Double(model.currentFrame))).concatenating(view)
    }
    private func posePoint(_ p: CGPoint) -> CGPoint { p.applying(poseView.inverted()) }

    /// Where the target turns and scales, in pose points.
    private func pivotPoint(at frame: Double? = nil) -> CGPoint {
        let pose = model.motion(of: model.motionTarget).pose(at: frame ?? Double(model.currentFrame))
        let p = model.restingPivot
        return CGPoint(x: p.x + pose.x, y: p.y + pose.y)
    }

    /// The path through time. Dots are frames, so their spacing shows the speed; rings are keys.
    private func updateMotionMarks() {
        for l in [trail, trailDots, trailKeys, pivotMark] { l.path = nil }
        guard isMoving else { return }
        if !model.motionTarget.isCamera, model.activeGroupID.map({ model.groupBox($0) != nil }) ?? (model.activeExposure != nil) {
            let c = pivotPoint().applying(poseView)
            let p = CGMutablePath()
            p.addEllipse(in: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14))
            for (dx, dy) in [(11.0, 0.0), (0, 11)] {
                p.move(to: CGPoint(x: c.x - dx, y: c.y - dy))
                p.addLine(to: CGPoint(x: c.x + dx, y: c.y + dy))
            }
            pivotMark.path = p
        }
        let keys = model.motion(of: model.motionTarget).keys
        guard model.showsTrail, let first = keys.first?.frame, let last = keys.last?.frame, last > first, last - first < 5000 else { return }
        let page = poseView
        let points = (first...last).map { pivotPoint(at: Double($0)).applying(page) }
        let line = CGMutablePath()
        line.addLines(between: points)
        trail.path = line
        trailDots.path = dotPath(points, 2.2)
        trailKeys.path = dotPath(keys.map { points[$0.frame - first] }, 5)
    }

    private func beginPose(at p: CGPoint) {
        guard let corners = poseCorners() else {
            model.show("Nothing is drawn here to move.")
            return
        }
        let c = posePoint(p), pivot = pivotPoint()
        func near(_ q: CGPoint) -> Bool { hypot(q.x - p.x, q.y - p.y) < 26 }
        var isCamera = false
        if case .camera = model.motionTarget { isCamera = true }
        if near(turnKnob(corners)) {
            action = .turnPose(center: pivot, last: c)
        } else if corners.contains(where: near) {
            action = .scalePose(center: pivot, last: c)
        } else if !isCamera && near(pivot.applying(poseView)) {
            action = .movePivot
        } else {
            action = .movePose(last: c)
        }
    }

    /// Top-left, top-right, bottom-right, bottom-left, in view points.
    private func selectionCorners(_ s: Selection) -> [CGPoint] {
        let b = s.bounds, m = s.transform.concatenating(art)
        return [CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.maxX, y: b.maxY), CGPoint(x: b.minX, y: b.maxY)].map { $0.applying(m) }
    }
    func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
    func turnKnob(_ c: [CGPoint]) -> CGPoint {
        let top = midpoint(c[0], c[1]), bottom = midpoint(c[2], c[3])
        let d = max(1, hypot(top.x - bottom.x, top.y - bottom.y))
        // The camera often fills the screen, so its handle hangs inside the frame.
        let reach: CGFloat = isMoving && model.motionTarget.isCamera ? -34 : 34
        return CGPoint(x: top.x + (top.x - bottom.x) / d * reach, y: top.y + (top.y - bottom.y) / d * reach)
    }

    // MARK: Zoom and pan

    func setView(_ t: CGAffineTransform) {
        view = t
        model.viewDirty = true
        let percent = Int((hypot(t.a, t.b) * metalLayer.contentsScale * 100).rounded())
        // Layout can run while SwiftUI is updating, so report back afterwards.
        if model.zoomPercent != percent { DispatchQueue.main.async { [model] in model.zoomPercent = percent } }
    }

    func fit() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let through = model.looksThroughCamera
        let w = CGFloat(through ? model.document.outputWidth : model.document.width), h = CGFloat(through ? model.document.outputHeight : model.document.height)
        let s = min((bounds.width - 40) / w, (bounds.height - 40) / h)
        isFitted = true
        setView(CGAffineTransform(translationX: (bounds.width - w * s) / 2, y: (bounds.height - h * s) / 2).scaledBy(x: s, y: s))
    }

    /// Applies a gesture to the selection if there is one, otherwise to the view.
    private func navigate(_ change: CGAffineTransform) {
        if model.selection != nil {
            let inCanvas = art.concatenating(change).concatenating(art.inverted())
            model.transformSelection { $0 = $0.concatenating(inCanvas) }
        } else {
            let next = view.concatenating(change)
            let scale = hypot(next.a, next.b)
            guard scale > 0.02, scale < 64 else { return }
            isFitted = false
            setView(next)
        }
    }

    func about(_ p: CGPoint, _ t: CGAffineTransform) -> CGAffineTransform {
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
            if quick != nil { evenOut(); return }
            // The pencil takes over from a resting hand; a second finger means a gesture.
            if current.type == .pencil { return }
            cancelAction()
            if new.type != .pencil { return }
        }
        let isFinger = new.type == .direct
        if isFinger && (!model.fingerDraws || (event?.touches(for: self)?.count ?? 1) > 1) { return }
        model.stop()
        touch = new
        quickPath = QuickPath()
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

    /// The active layer's own pixels to view points. Differs from `view` once the layer has moved.
    var art: CGAffineTransform { model.activeMatrix.concatenating(view) }
    func canvasPoint(_ p: CGPoint) -> CGPoint { p.applying(art.inverted()) }
    func pagePoint(_ p: CGPoint) -> CGPoint { p.applying(view.inverted()) }

    func sample(_ t: UITouch) -> StrokeSample {
        let p = canvasPoint(t.preciseLocation(in: self))
        guard t.type == .pencil else { return StrokeSample(position: p, pressure: 0.8) }
        // A relaxed stroke reads about 1.0, so scale to leave room on both sides.
        let pressure = pow(min(1, max(0, t.force / 3)), 0.6)
        let tilt = min(1, max(0, (.pi / 4 - t.altitudeAngle) / (.pi / 6)))
        let art = self.art
        let turn = atan2(art.b, art.a)
        return StrokeSample(position: p, pressure: pressure, tilt: tilt, azimuth: t.azimuthAngle(in: self) - turn)
    }

    private func begin(at p: CGPoint, _ t: UITouch) {
        let c = canvasPoint(p)
        action = .none
        clearGuide()
        if model.simplifying != nil { model.show("Tap Apply or Cancel first."); return }
        if model.movesGuides, model.quickEdit == nil, let g = model.document.perspective {
            func away(_ q: PerspectiveGuide.Point) -> CGFloat {
                let v = CGPoint(x: q.x, y: q.y).applying(view)
                return hypot(v.x - p.x, v.y - p.y)
            }
            if let i = g.points.indices.min(by: { away(g.points[$0]) < away(g.points[$1]) }), away(g.points[i]) < 40 { action = .guide(i) } else {
                model.show("Drag a round handle to move a vanishing point. Zoom out if you can't see one.")
            }
            return
        }
        if model.quickEdit == nil, beginRig(at: p, c) { return }
        if beginVector(at: p, c, t) { return }
        switch model.tool {
        case .brush, .eraser:
            guard model.canPaint() else { return }
            let brush = scaledBrush()
            if brush.kind != nil {
                guard let target = model.paintTarget, !model.renderer.isEmpty(target) else { model.show("There's no paint here to \(brush.kind == .blur ? "blur" : "smudge")."); return }
                action = .stroke
                isSmearing = true
                strokeBrush = brush
                builder = StrokeBuilder(brush: brush, seed: UInt64.random(in: 1...UInt64.max))
                model.renderer.beginSmear(on: target, layer: model.activeLayerID, isMask: model.isMasking)
                add(sample(t))
                return
            }
            action = .stroke
            strokeBrush = brush
            builder = StrokeBuilder(brush: strokeBrush!, seed: UInt64.random(in: 1...UInt64.max))
            model.renderer.beginStroke()
            add(sample(t))
        case .line, .rectangle, .ellipse:
            guard model.canPaint(), let kind = model.tool.shape else { return }
            strokeBrush = scaledBrush()
            strokeBrush?.kind = nil
            action = .shape(kind, from: c, to: c)
        case .move:
            if model.looksThroughCamera { model.show("Leave the camera view to move things.") } else { beginPose(at: p) }
        case .pen, .points, .text, .bones, .pose, .weights:
            break // Handled by beginVector and beginRig.
        case .fill:
            model.fill(at: c)
        case .eyedropper:
            guard !model.looksThroughCamera else { model.show("Leave the camera view to pick colors."); return }
            action = .pick
            model.pickColor(at: pagePoint(p))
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

    /// Keeps the mark the size it looks in the tool rail, however far the layer is scaled.
    func scaledBrush() -> Brush {
        var b = model.brush
        if !b.isPixel { b.size /= max(0.02, Double(model.activeMatrix.meanScale)) }
        return b
    }

    private func add(_ s: StrokeSample) {
        let erases = model.isErasing || isSmearing
        guard let stamps = builder?.add(erases ? s : guided(s)) else { return }
        send(stamps)
    }

    /// Only freehand strokes snap. Perspective lines already straighten them.
    private var canQuickShape: Bool {
        guard model.quickShapes, quick == nil, touch != nil, !linesFollowGuides else { return false }
        if case .stroke = vectorAction { return true }
        if case .stroke = action { return !isSmearing }
        return false
    }

    func send(_ stamps: [Stamp]) {
        let w = Double(model.document.width), h = Double(model.document.height)
        if isSmearing, let b = strokeBrush {
            let sides = model.symmetry.mirrored(Stamp(x: 0, y: 0, size: 1, angle: 0, flow: 1), width: w, height: h).count
            model.renderer.smear(stamps.flatMap { model.symmetry.mirrored($0, width: w, height: h) }, sides: sides, brush: b, keepsAlpha: !model.isMasking && model.activeLayer?.alphaLock == true)
            strokeDirty = true
            return
        }
        model.renderer.add(stamps.flatMap { model.symmetry.mirrored($0, width: w, height: h) }, brush: strokeBrush ?? model.brush)
        strokeDirty = true
    }

    private func move(_ touches: [UITouch]) {
        if let last = touches.last, quick != nil { dragQuick(to: last.preciseLocation(in: self)); return }
        if canQuickShape { for t in touches { quickPath.add(t.preciseLocation(in: self), sample(t)) } }
        if moveRig(touches) { return }
        if moveVector(touches) { return }
        guard let last = touches.last else { return }
        let c = canvasPoint(last.preciseLocation(in: self))
        switch action {
        case .none: break
        case .stroke: for t in touches { add(sample(t)) }
        case .shape(let kind, let from, _):
            let follows = kind == .line && linesFollowGuides
            let to = follows ? guidedEnd(from: from, to: c) : c
            action = .shape(kind, from: from, to: to)
            model.renderer.beginStroke()
            send(kind.stamps(from: from, to: to, even: model.evenShapes && !follows, brush: strokeBrush ?? model.brush))
        case .guide(let i):
            let q = pagePoint(last.preciseLocation(in: self))
            model.editLive { d in
                guard d.perspective?.points.indices.contains(i) == true else { return }
                d.perspective!.points[i] = PerspectiveGuide.Point(x: Double(q.x), y: Double(q.y))
            }
        case .pick: model.pickColor(at: pagePoint(last.preciseLocation(in: self)))
        case .movePose(let from):
            let q = posePoint(last.preciseLocation(in: self))
            action = .movePose(last: q)
            model.setPose { $0.x += q.x - from.x; $0.y += q.y - from.y }
        case .scalePose(let center, let from):
            let q = posePoint(last.preciseLocation(in: self))
            let old = hypot(from.x - center.x, from.y - center.y), new = hypot(q.x - center.x, q.y - center.y)
            guard old > 1, new > 2 else { return }
            action = .scalePose(center: center, last: q)
            // A bigger camera frame sees more, so its zoom goes down.
            var k = new / old
            if case .camera = model.motionTarget { k = old / new }
            model.setPose { $0.scaleX *= k; $0.scaleY *= k }
        case .turnPose(let center, let from):
            let q = posePoint(last.preciseLocation(in: self))
            action = .turnPose(center: center, last: q)
            let d = atan2(q.y - center.y, q.x - center.x) - atan2(from.y - center.y, from.x - center.x)
            let degrees = Double(atan2(sin(d), cos(d))) * 180 / Double.pi
            model.setPose { $0.rotation += degrees }
        case .movePivot:
            model.editMotion("Move Pivot", of: model.motionTarget, live: true) {
                $0.setPivot(x: c.x, y: c.y, width: Double(model.document.width), height: Double(model.document.height))
            }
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
        endRig()
        endVector()
        var draft: ShapeDraft?
        if case .stroke = action, let q = quick, let b = strokeBrush { draft = ShapeDraft(shape: q.shown.shape, pressure: q.pressure, brush: b, paint: model.currentPaint, frame: model.currentFrame) }
        if case .shape(let kind, let from, let to) = action, let b = strokeBrush {
            let isEven = model.evenShapes && !(kind == .line && linesFollowGuides)
            draft = ShapeDraft(shape: .shape(kind, from: from, to: to, even: isEven), pressure: StrokeSample(position: .zero).pressure, brush: b, paint: model.currentPaint, frame: model.currentFrame)
        }
        switch action {
        case .stroke:
            if quick == nil, let tail = builder?.finish() { send(tail) }
            if isSmearing { model.paint(strokeBrush?.kind == .blur ? "Blur" : "Smudge") { model.renderer.commitSmear(to: $0) } } else { commitStroke(model.isErasing ? "Erase" : (quick == nil ? "Brush Stroke" : "QuickShape"), draft) }
        case .shape(_, let from, let to):
            if hypot(to.x - from.x, to.y - from.y) > 1 { commitStroke("Shape", draft) } else { model.renderer.endPreview(); model.canvasChanged() }
        case .lasso:
            if lasso.count > 3 {
                let p = CGMutablePath()
                p.addLines(between: lasso)
                p.closeSubpath()
                model.select(p)
            }
        case .movePose: model.endLiveEdit("Move")
        case .scalePose: model.endLiveEdit("Scale")
        case .turnPose: model.endLiveEdit("Rotate")
        case .movePivot: model.endLiveEdit("Move Pivot")
        case .guide: model.endLiveEdit("Move Vanishing Point")
        default: break
        }
        reset()
    }

    private func commitStroke(_ name: String, _ draft: ShapeDraft?) {
        let paint = model.currentPaint
        if model.paint(name, { model.renderer.commitStroke(to: $0, paint: paint) }) { model.shapeDraft = draft }
    }

    private func cancelAction() {
        cancelRig()
        cancelVector()
        switch action {
        case .stroke, .shape: model.renderer.endPreview()
        case .movePose, .scalePose, .turnPose, .movePivot, .guide: model.cancelLiveEdit()
        default: break
        }
        reset()
        touch = nil
    }

    private func reset() {
        action = .none
        isSmearing = false
        endQuick()
        clearGuide()
        builder = nil
        strokeDirty = model.penShape != nil
        lasso = []
        model.canvasChanged()
    }
}
