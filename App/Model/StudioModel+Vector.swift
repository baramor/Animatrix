import SwiftUI

/// Everything specific to vector layers.
extension StudioModel {
    var isVector: Bool { activeLayer?.isVector ?? false }

    /// Artwork of the drawing under the playhead, as drawn rather than part-way through a morph.
    var activeArt: VectorArt? { activeExposure.flatMap { document.vectors[$0.drawing] } }

    var selectedShape: VShape? {
        guard selectedShapes.count == 1, let art = activeArt else { return nil }
        return art.shapes.first { selectedShapes.contains($0.id) }
    }

    func drawingBounds(_ drawing: UUID) -> CGRect? {
        if let art = document.vectors[drawing] { return art.bounds }
        return isVector ? nil : renderer.bounds(of: drawing)
    }

    func deselectShapes() {
        finishText()
        if !selectedShapes.isEmpty { selectedShapes = [] }
        if selectedNode != nil { selectedNode = nil }
    }

    /// Drops anything selected that an undo or edit has removed.
    func checkVectorSelection() {
        guard !selectedShapes.isEmpty else { return }
        let ids = Set(activeArt?.shapes.map(\.id) ?? [])
        if !selectedShapes.isSubset(of: ids) { selectedShapes.formIntersection(ids) }
        if let n = selectedNode, n >= selectedShape?.nodes.count ?? 0 { selectedNode = nil }
    }

    /// Part-way through a morph there is no drawing to change, so go to the one it starts from.
    /// Returns true if it had to move.
    func leaveMorph() -> Bool {
        guard let e = activeExposure, e.morph != nil, currentFrame != e.start else { return false }
        go(to: e.start)
        show("This frame is a morph, so here is the drawing it starts from.")
        return true
    }

    /// Changes the artwork under the playhead, making a drawing there if the cell is empty.
    func editArt(_ name: String, live: Bool = false, _ change: (inout VectorArt) -> Void) {
        guard isVector, canPaint(), let i = activeLayerIndex else { return }
        let frame = currentFrame, length = newDrawingLength
        func apply(_ doc: inout AnimDocument) {
            var id = doc.layers[i].exposure(at: frame)?.drawing
            if id == nil {
                id = UUID()
                doc.layers[i].addDrawing(id!, at: frame, length: length)
            }
            change(&doc.vectors[id!, default: VectorArt()])
        }
        if live { editLive(apply) } else { edit(name, apply) }
    }

    func editSelected(_ name: String, live: Bool = false, _ change: (inout VShape) -> Void) {
        let ids = selectedShapes
        editArt(name, live: live) { art in
            for i in art.shapes.indices where ids.contains(art.shapes[i].id) { change(&art.shapes[i]) }
        }
    }

    // MARK: Drawing

    /// Turns pencil samples into a shape with the current brush's look.
    func vectorStroke(_ points: [VPoint], brush b: Brush, scale: Double) -> VShape {
        var ink = color
        ink.a = 1
        return VShape(nodes: CurveFit.nodes(for: points, tolerance: 0.9 / max(0.05, scale), width: b.size), stroke: ink, width: b.size, opacity: b.opacity)
    }

    func styled(_ shape: VShape, brush b: Brush) -> VShape {
        var s = shape
        s.stroke = color
        s.width = b.size
        s.opacity = b.opacity
        if fillsNewShapes && shape.isClosed { s.fill = VFill(color: color) }
        return s
    }

    func addShape(_ name: String, _ shape: VShape) {
        guard !shape.nodes.isEmpty else { return }
        editArt(name) { $0.shapes.append(shape) }
        noteColor()
    }

    /// Tapping inside a shape fills it; tapping a line recolors it.
    func fillShape(at p: CGPoint, slack: Double) {
        guard let art = activeArt else { show("Draw a shape first, then tap it to fill it."); return }
        let c = color
        if let i = art.shapes.lastIndex(where: { s in s.stroke != nil && s.text == nil && (s.nearest(p.x, p.y).map { $0.distance <= s.width * $0.w / 2 + slack * 0.4 } ?? false) }) {
            editArt("Recolor Line") { $0.shapes[i].stroke = c }
        } else if let i = art.shapes.lastIndex(where: { $0.isInside(p.x, p.y) }) {
            editArt("Fill Shape") {
                let angle = $0.shapes[i].fill?.angle ?? 90
                $0.shapes[i].fill = VFill(color: c, end: nil, angle: angle)
            }
        } else {
            show("Tap a line, or inside one that loops around.")
            return
        }
        noteColor()
    }

    /// Removes whole shapes under the eraser.
    func eraseShapes(at p: CGPoint, slack: Double) {
        guard let art = activeArt, art.hit(p.x, p.y, slack: slack) != nil else { return }
        editArt("Erase Shapes", live: true) { a in a.shapes.removeAll { $0.isHit(p.x, p.y, slack: slack) } }
    }

    func selectShapes(in loop: CGPath) {
        let found = (activeArt?.shapes ?? []).filter { s in s.nodes.contains { loop.contains(CGPoint(x: $0.x, y: $0.y)) } }.map(\.id)
        guard !found.isEmpty else { show("No shapes inside that loop."); return }
        tool = .points
        selectedShapes = Set(found)
        selectedNode = nil
    }

    // MARK: Pen

    func undoPenPoint() {
        guard var s = penShape else { return }
        s.nodes.removeLast()
        penShape = s.nodes.isEmpty ? nil : s
        canvasChanged()
    }

    func finishPen(closed: Bool = false) {
        guard var s = penShape else { return }
        penShape = nil
        renderer.previewShape(nil, layer: activeLayerID, matrix: .identity)
        canvasChanged()
        guard s.nodes.count > 1 else { return }
        s.isClosed = closed && s.nodes.count > 2
        if s.isClosed && fillsNewShapes { s.fill = VFill(color: s.stroke ?? color) }
        addShape("Pen Path", s)
    }

    // MARK: Selected shapes and points

    func deleteSelectedShapes() {
        let ids = selectedShapes
        editArt("Delete Shapes") { a in a.shapes.removeAll { ids.contains($0.id) } }
        deselectShapes()
    }

    func deleteSelectedNode() {
        guard let i = selectedNode, let s = editedShape, i < s.nodes.count else { return }
        if quickEdit != nil {
            guard s.nodes.count > 2 else { return }
            selectedNode = nil
            editPoints("Delete Point") { $0.nodes.remove(at: i) }
            return
        }
        if s.nodes.count <= 2 { deleteSelectedShapes(); return }
        selectedNode = nil
        editSelected("Delete Point") { $0.nodes.remove(at: i) }
    }

    func duplicateSelectedShapes() {
        let ids = selectedShapes
        var copies: Set<UUID> = []
        editArt("Duplicate Shapes") { a in
            for s in a.shapes where ids.contains(s.id) {
                var c = s.transformed(Affine(tx: 24, ty: 24))
                c.id = UUID()
                copies.insert(c.id)
                a.shapes.append(c)
            }
        }
        selectedNode = nil
        selectedShapes = copies
    }

    /// Steps the selected shape up (+1) or down (-1) among the others.
    func restackSelected(_ delta: Int) {
        guard let id = selectedShape?.id, let i = activeArt?.index(of: id), activeArt!.shapes.indices.contains(i + delta) else { return }
        editArt("Reorder Shapes") { $0.shapes.swapAt(i, i + delta) }
    }

    // MARK: Morphs and conversion

    /// Whether the drawing under the playhead has another straight after it to turn into.
    var canMorph: Bool {
        guard isVector, let l = activeLayer, let i = l.exposureIndex(at: currentFrame) else { return false }
        return i + 1 < l.exposures.count
    }

    func setMorph(_ ease: Ease?) {
        guard canMorph, let l = activeLayerIndex, let i = document.layers[l].exposureIndex(at: currentFrame) else { return }
        edit(ease == nil ? "Remove Morph" : "Morph") { $0.layers[l].exposures[i].morph = ease }
        if ease != nil && document.layers[l].exposures[i].length < 3 { show("Hold this drawing longer to see more of the morph.") }
    }

    /// Turns a vector layer into an ordinary painted one. Morphs become single drawings.
    func convertToPainted(_ id: UUID) {
        guard let l = document.index(of: id), document.layers[l].isVector else { return }
        finishPen()
        deselectShapes()
        var layer = document.layers[l]
        var made: [UUID: UUID] = [:]
        var frames: [Exposure] = []
        for e in layer.exposures {
            if e.morph != nil {
                // Each in-between becomes its own drawing.
                for f in e.start..<e.end {
                    let new = UUID()
                    renderer.paintArt(document.art(layer, at: f) ?? VectorArt(), into: new)
                    frames.append(Exposure(drawing: new, start: f, length: 1))
                }
            } else {
                let new = made[e.drawing] ?? UUID()
                if made[e.drawing] == nil {
                    made[e.drawing] = new
                    renderer.paintArt(document.vectors[e.drawing] ?? VectorArt(), into: new)
                }
                frames.append(Exposure(drawing: new, start: e.start, length: e.length))
            }
        }
        layer.exposures = frames
        layer.kind = nil
        edit("Convert to Painted Layer") { $0.layers[l] = layer }
        if tool.needsVector { tool = .brush }
        refreshThumbnails(Set(frames.map(\.drawing)))
    }
}
