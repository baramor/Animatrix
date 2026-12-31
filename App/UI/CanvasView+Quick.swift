import UIKit

/// Where the pencil has been during a stroke, and since when it has been still.
struct QuickPath {
    /// On the layer.
    var points: [QuickShape.P] = []
    var pressure = 0.0
    private(set) var spot: CGPoint?
    private(set) var since = CACurrentMediaTime()
    /// Already looked at while resting here.
    var isChecked = false

    mutating func add(_ p: CGPoint, _ s: StrokeSample) {
        points.append(QuickShape.P(x: Double(s.position.x), y: Double(s.position.y)))
        pressure += s.pressure
        // A resting hand still trembles a little.
        if let spot, hypot(spot.x - p.x, spot.y - p.y) < 5 { return }
        spot = p
        since = CACurrentMediaTime()
        isChecked = false
    }
}

/// A recognized shape that still follows the pencil.
struct QuickHold {
    let first: QuickShape
    let start: CGPoint
    let pressure: Double
    var shape: QuickShape
    var isEven = false
    var hasMoved = false

    var shown: QuickShape { isEven ? shape.even : shape }
}

extension CanvasUIView {
    static let holdTime = 0.45

    /// Runs on every screen refresh while a stroke is being drawn.
    func checkForHold() {
        guard !quickPath.isChecked, let spot = quickPath.spot, CACurrentMediaTime() - quickPath.since > Self.holdTime else { return }
        quickPath.isChecked = true
        let scale = Double(max(0.02, art.meanScale))
        guard let shape = QuickShape.recognize(quickPath.points, size: 36 / scale) else { return }
        quick = QuickHold(first: shape, start: spot, pressure: quickPath.pressure / Double(max(1, quickPath.points.count)), shape: shape)
        // Other fingers now even the shape out instead of moving the canvas or undoing.
        gestureRecognizers?.forEach { $0.isEnabled = false }
        announceQuick()
        showQuick()
    }

    func dragQuick(to p: CGPoint) {
        guard var q = quick else { return }
        if !q.hasMoved, hypot(p.x - q.start.x, p.y - q.start.y) < 6 { return }
        q.hasMoved = true
        let a = canvasPoint(q.start), b = canvasPoint(p)
        q.shape = q.first.dragged(from: QuickShape.P(x: Double(a.x), y: Double(a.y)), to: QuickShape.P(x: Double(b.x), y: Double(b.y)))
        quick = q
        showQuick()
    }

    /// Touching with another finger makes the shape perfect; touching again goes back.
    func evenOut() {
        quick?.isEven.toggle()
        announceQuick()
        showQuick()
    }

    private func announceQuick() {
        guard let q = quick else { return }
        var text = q.shown.name
        if !q.isEven {
            switch q.shape.figure {
            case .ellipse where text != "Circle": text += ". Tap with another finger for a circle."
            case .polygon(let p) where p.count == 4 && text != "Square": text += ". Tap with another finger for a square."
            case .polygon(let p) where p.count == 3: text += ". Tap with another finger to make the sides equal."
            default: break
            }
        } else if case .polygon(let p) = q.shape.figure, p.count == 3 { text = "Equal sides" }
        model.show(text)
    }

    private func showQuick() {
        guard let q = quick else { return }
        if case .stroke = vectorAction { strokeDirty = true; return }
        model.renderer.beginStroke()
        send(q.shown.stamps(brush: strokeBrush ?? model.brush, pressure: q.pressure))
    }

    /// The shape as editable points, as thick as the stroke was on average.
    func quickVector() -> VShape? {
        guard let q = quick, let b = vectorBrush else { return nil }
        var s = q.shown.shape
        let w = vectorPoints.isEmpty ? 1 : vectorPoints.reduce(0) { $0 + $1.w } / Double(vectorPoints.count)
        for i in s.nodes.indices { s.nodes[i].w = w }
        return model.styled(s, brush: b)
    }

    func endQuick() {
        guard quick != nil else { return }
        quick = nil
        gestureRecognizers?.forEach { $0.isEnabled = true }
    }
}
