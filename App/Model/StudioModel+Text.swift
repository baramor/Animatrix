import SwiftUI

/// Words on vector layers.
extension StudioModel {
    var editedText: VShape? { textEdit.flatMap { id in activeArt?.shapes.first { $0.id == id } } }

    /// Puts new text down and opens it for typing. On a painted layer it gets a layer of its own,
    /// which shows from here to the end of the film.
    func addText(at p: CGPoint, page: CGPoint) {
        finishSelection()
        finishPen()
        guard !looksThroughCamera else { show("Leave the camera view to add text."); return }
        var t = VText(string: "Text", size: (Double(document.height) * 0.13).rounded())
        t.font = Settings.load("textFont") ?? t.font
        t = TextLayout.measured(t)
        var ink = color
        ink.a = 1
        let shape: VShape
        if isVector {
            guard canPaint(), !leaveMorph() else { return }
            shape = VShape(text: t, at: Double(p.x), Double(p.y), color: ink)
            editArt("Add Text") { $0.shapes.append(shape) }
            guard activeArt?.index(of: shape.id) != nil else { return }
        } else {
            shape = VShape(text: t, at: Double(page.x), Double(page.y), color: ink)
            let used = Set(document.layers.map(\.name)), drawing = UUID(), frame = currentFrame
            var layer = AnimLayer(name: (1...).lazy.map { $0 == 1 ? "Text" : "Text \($0)" }.first { !used.contains($0) }!)
            layer.kind = .vector
            layer.exposures = [Exposure(drawing: drawing, start: frame, length: max(newDrawingLength, document.frameCount - frame))]
            let at = (activeLayerIndex ?? document.layers.count - 1) + 1
            edit("Add Text") {
                $0.vectors[drawing] = VectorArt(shapes: [shape])
                $0.layers.insert(layer, at: at)
            }
            activate(layer.id)
        }
        noteColor()
        selectedNode = nil
        selectedShapes = [shape.id]
        openText(isNew: true)
    }

    func openText(isNew: Bool = false) {
        guard let s = selectedShape, s.text != nil, canPaint() else { return }
        stop()
        isNewText = isNew
        textEdit = s.id
    }

    /// Changes the words or their look while the editor is open.
    func editText(_ name: String = "Edit Text", live: Bool = true, _ change: (inout VText) -> Void) {
        guard let s = editedText ?? selectedShape, var t = s.text else { return }
        change(&t)
        let new = TextLayout.measured(t), id = s.id
        if new == s.text { return }
        editArt(name, live: live) { a in if let i = a.index(of: id) { a.shapes[i].setText(new) } }
    }

    func setFont(_ name: String) {
        Settings.save(name, "textFont")
        editText { $0.font = name }
        if textEdit == nil { endLiveEdit("Font") }
    }

    /// Closes the editor. Text left empty goes away.
    func finishText() {
        guard let id = textEdit else { return }
        let isEmpty = editedText?.text?.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? false
        if isEmpty { editArt("Edit Text", live: true) { a in a.shapes.removeAll { $0.id == id } } }
        textEdit = nil
        endLiveEdit("Edit Text")
    }

    /// Letters become ordinary shapes, one for each, with points to edit.
    func textToShapes() {
        finishText()
        guard let s = selectedShape, let t = s.text, let m = s.textMatrix else { return }
        let layout = TextLayout.of(t)
        let made = TextOutline.paths(layout.loops).map { n -> VShape in
            var v = VShape(nodes: n, isClosed: true).transformed(m)
            v.fill = s.fill
            v.stroke = s.width > 0 ? s.stroke : nil
            v.width = s.width
            v.opacity = s.opacity
            return v
        }
        guard !made.isEmpty else { show(layout.hasEmoji ? "Emoji are pictures, so they can't become shapes." : "There are no letters to turn into shapes."); return }
        editArt("Text to Shapes") { a in
            guard let i = a.index(of: s.id) else { return }
            a.shapes.replaceSubrange(i...i, with: made)
        }
        tool = .points
        selectedShapes = Set(made.map(\.id))
        if layout.hasEmoji { show("Emoji are pictures, so only the letters became shapes.") }
    }
}
