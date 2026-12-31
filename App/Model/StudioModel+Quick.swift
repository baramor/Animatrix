import SwiftUI

/// Moving the points of a shape after it was drawn.
extension StudioModel {
    /// Whatever the point handles act on.
    var editedShape: VShape? { quickEdit?.shape ?? selectedShape }

    func editPoints(_ name: String, live: Bool = false, _ change: (inout VShape) -> Void) {
        guard var q = quickEdit else { editSelected(name, live: live, change); return }
        let old = q.shape
        change(&q.shape)
        guard q.shape != old else { return }
        q.isChanged = true
        quickEdit = q
        quickEditDirty = true
    }

    /// Opens the shape just drawn. On a painted layer it is lifted off and painted again when done.
    func editDrawnShape() {
        finishSelection()
        guard let d = shapeDraft else { return }
        stop()
        if d.isVector {
            tool = .points
            selectedShapes = [d.shape.id]
            selectedNode = nil
            shapeDraft = nil
            return
        }
        undo()
        go(to: d.frame)
        selectedNode = nil
        quickEdit = d
        quickEditDirty = true
    }

    private func stampQuickEdit(_ q: ShapeDraft) {
        let w = Double(document.width), h = Double(document.height)
        renderer.beginStroke()
        renderer.add(QuickShape.stamps(along: q.shape, brush: q.brush, pressure: q.pressure).flatMap { symmetry.mirrored($0, width: w, height: h) }, brush: q.brush)
    }

    /// Shows the shape as it is now. Called by the canvas before it draws.
    func showQuickEdit() {
        guard quickEditDirty, let q = quickEdit else { return }
        quickEditDirty = false
        stampQuickEdit(q)
        renderer.previewStroke(on: paintTarget, layer: activeLayerID, isMask: isMasking, paint: q.paint)
        compositeDirty = true
    }

    func finishQuickEdit() {
        guard let q = quickEdit else { return }
        guard q.isChanged else { cancelQuickEdit(); return }
        quickEdit = nil
        selectedNode = nil
        stampQuickEdit(q)
        if paint("Edit Shape", { renderer.commitStroke(to: $0, paint: q.paint) }) { shapeDraft = q }
        canvasChanged()
    }

    /// Puts the shape back as it was drawn.
    func cancelQuickEdit() {
        guard quickEdit != nil else { return }
        quickEdit = nil
        selectedNode = nil
        renderer.endPreview()
        redo()
        canvasChanged()
    }
}
