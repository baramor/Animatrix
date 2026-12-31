import SwiftUI

/// Shapes having their points thinned out, before that is settled.
struct SimplifyJob {
    let drawing: UUID
    let makers: [Simplifier]
    let before: Int
    var after: Int
    var amount = 0.42
    /// Do the same to every other drawing on the layer.
    var isEverywhere = false
    /// How many other drawings there are.
    let others: Int
    let scale: Double

    /// How far a path may stray, in pixels.
    var tolerance: Double { scale * 0.25 * pow(80, amount) }
}

extension StudioModel {
    /// Starts on the picked shapes, or on the whole drawing if nothing is picked.
    func startSimplify() {
        guard isVector, canPaint(), !leaveMorph() else { return }
        finishSelection()
        finishPen()
        guard let e = activeExposure, let art = activeArt else { show("There's nothing drawn here to simplify."); return }
        let picked = art.shapes.filter { (selectedShapes.isEmpty || selectedShapes.contains($0.id)) && $0.text == nil }
        let count = picked.reduce(0) { $0 + $1.nodes.count }
        guard picked.contains(where: { $0.nodes.count > ($0.isClosed ? 3 : 2) }) else { show("This already has as few points as it can."); return }
        let scale = max(0.25, Double(max(document.width, document.height)) / 1920), most = scale * 20
        let others = Set(activeLayer?.exposures.map(\.drawing) ?? []).subtracting([e.drawing]).count
        let begin: ([Simplifier]) -> Void = { [weak self] makers in
            guard let self, activeExposure?.drawing == e.drawing else { return }
            tool = .points
            selectedNode = nil
            simplifying = SimplifyJob(drawing: e.drawing, makers: makers, before: count, after: count, others: others, scale: scale)
            setSimplify(0.42)
        }
        if count < 1200 { begin(picked.map { Simplifier($0, upTo: most) }); return }
        work("Looking at \(count) points") { report in
            var out: [Simplifier] = []
            for (n, s) in picked.enumerated() {
                try Task.checkCancellation()
                out.append(Simplifier(s, upTo: most))
                report(Double(n + 1) / Double(picked.count))
            }
            return out
        } then: { begin($0) }
    }

    func setSimplify(_ amount: Double) {
        guard var job = simplifying else { return }
        job.amount = amount
        let made = job.makers.map { $0.result(within: job.tolerance) }
        job.after = made.reduce(0) { $0 + $1.nodes.count }
        simplifying = job
        let new = Dictionary(uniqueKeysWithValues: made.map { ($0.id, $0) }), id = job.drawing
        editLive { d in
            guard var art = d.vectors[id] else { return }
            for i in art.shapes.indices { if let s = new[art.shapes[i].id] { art.shapes[i] = s } }
            d.vectors[id] = art
        }
    }

    /// Keeps the result. `everywhere` goes on to the layer's other drawings.
    func finishSimplify(everywhere: Bool = false) {
        guard let job = simplifying else { return }
        simplifying = nil
        guard everywhere, job.isEverywhere, let layer = activeLayer else {
            endLiveEdit("Simplify Points")
            if job.after < job.before { show("\(job.before) points became \(job.after).") }
            return
        }
        cancelLiveEdit()
        let all = Set(layer.exposures.map(\.drawing)).compactMap { id in document.vectors[id].map { (id, $0) } }, tolerance = job.tolerance
        work("Simplifying \(all.count) drawings") { report in
            var out: [UUID: VectorArt] = [:]
            for (n, (id, art)) in all.enumerated() {
                var art = art
                for i in art.shapes.indices {
                    try Task.checkCancellation()
                    art.shapes[i] = art.shapes[i].simplified(within: tolerance)
                }
                out[id] = art
                report(Double(n + 1) / Double(all.count))
            }
            return out
        } then: { [weak self] made in
            guard let self else { return }
            let before = all.reduce(0) { $0 + $1.1.pointCount }, after = made.values.reduce(0) { $0 + $1.pointCount }
            edit("Simplify Points") { d in for (id, art) in made { d.vectors[id] = art } }
            show("\(before) points became \(after), across \(made.count) drawings.")
        }
    }

    func cancelSimplify() {
        guard simplifying != nil else { return }
        simplifying = nil
        cancelLiveEdit()
    }
}
