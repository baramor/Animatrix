import SwiftUI

/// Look and timing of vector shapes.
struct ShapePanel: View {
    @Bindable var model: StudioModel
    @State private var showsFonts = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.isVector { vectorControls } else {
                Text("Shapes live on vector layers. Their lines stay sharp at any size, and you can reshape, recolor and morph them after drawing.")
                    .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                Button { model.addLayer(vector: true) } label: {
                    Text("Add Vector Layer").fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 40)
                        .foregroundStyle(Theme.onAccent).background(Theme.accent, in: RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(PressStyle())
            }
        }
        .font(.subheadline)
        .sheet(isPresented: $showsFonts) { FontPicker { model.setFont($0) } }
    }

    @ViewBuilder private var vectorControls: some View {
        if let s = model.selectedShape, let t = s.text { textStyle(s, t) } else if let s = model.selectedShape { style(s) } else {
            Text(model.selectedShapes.count > 1 ? "\(model.selectedShapes.count) shapes selected. Drag to move them together." : "Pick the Edit Points tool and tap a shape to change it.")
                .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            Toggle("Fill new closed shapes", isOn: $model.fillsNewShapes)
        }
        if model.selectedShape?.text == nil, let count = model.activeArt?.pointCount, count > 3 {
            Button(model.selectedShapes.isEmpty ? "Simplify points in this drawing" : "Simplify points") { model.startSimplify() }
                .disabled(model.simplifying != nil)
        }
        Theme.line.frame(height: 1)
        morph
        Theme.line.frame(height: 1)
        Button("Convert layer to painted") { model.convertToPainted(model.activeLayerID) }
    }

    private func color(_ title: String, _ value: RGBA, _ set: @escaping (inout VShape, RGBA) -> Void) -> some View {
        ColorPicker(title, selection: Binding { Color(value) } set: { c in
            var new = RGBA(c)
            new.a = Double(min(max(c.resolve(in: EnvironmentValues()).opacity, 0), 1))
            model.editSelected("Shape Color") { set(&$0, new) }
        })
    }

    private func slider(_ title: String, _ value: Double, _ range: ClosedRange<Double>, curved: Bool = false, _ format: @escaping (Double) -> String, _ set: @escaping (inout VShape, Double) -> Void) -> some View {
        LabeledSlider(title: title, value: Binding { value } set: { v in model.editSelected(title, live: true) { set(&$0, v) } }, range: range, curved: curved,
                      format: format, onEnd: { model.endLiveEdit(title) })
    }

    private func textSlider(_ title: String, _ value: Double, _ range: ClosedRange<Double>, _ format: @escaping (Double) -> String, _ set: @escaping (inout VText, Double) -> Void) -> some View {
        LabeledSlider(title: title, value: Binding { value } set: { v in model.editText(title) { set(&$0, v) } }, range: range, format: format,
                      onEnd: { if model.textEdit == nil { model.endLiveEdit(title) } })
    }

    @ViewBuilder private func textStyle(_ s: VShape, _ t: VText) -> some View {
        Button("Edit words") { model.openText() }.disabled(model.textEdit != nil)
        FontMenu(model: model, font: t.font) { showsFonts = true }
        textSlider("Letter spacing", t.tracking, -0.15...0.6, { "\(Int(($0 * 100).rounded()))%" }) { $0.tracking = $1 }
        textSlider("Line spacing", t.leading, 0.6...2.5, { "\(Int(($0 * 100).rounded()))%" }) { $0.leading = $1 }
        fillStyle(s)
        Toggle("Outline", isOn: Binding { s.stroke != nil } set: { on in
            // Whichever of black and white stands out.
            let f = s.fill?.color ?? RGBA(r: 0, g: 0, b: 0), isDark = f.r * 0.3 + f.g * 0.59 + f.b * 0.11 < 0.5, v = isDark ? 1.0 : 0.0
            let height = s.textMatrix.map { t.size * hypot($0.c, $0.d) } ?? t.size
            model.editSelected("Outline") { $0.stroke = on ? RGBA(r: v, g: v, b: v) : nil; $0.width = on ? max(1, height * 0.05) : 0 }
        })
        if let stroke = s.stroke {
            color("Outline color", stroke) { $0.stroke = $1 }
            slider("Outline width", s.width, 0.5...100, curved: true, { String(format: "%.1f px", $0) }) { $0.width = $1 }
        }
        slider("Opacity", s.opacity, 0...1, { "\(Int(($0 * 100).rounded()))%" }) { $0.opacity = $1 }
        Button("Turn into shapes") { model.textToShapes() }
    }

    @ViewBuilder private func style(_ s: VShape) -> some View {
        Toggle("Line", isOn: Binding { s.stroke != nil } set: { on in
            let c = model.color
            model.editSelected("Line") { $0.stroke = on ? c : nil }
        })
        if let stroke = s.stroke {
            color("Line color", stroke) { $0.stroke = $1 }
            slider("Line width", s.width, 0.5...200, curved: true, { String(format: "%.1f px", $0) }) { $0.width = $1 }
            if let i = model.selectedNode, i < s.nodes.count {
                slider("Width at this point", s.nodes[i].w, 0...1, { "\(Int(($0 * 100).rounded()))%" }) { $0.nodes[i].w = $1 }
            }
            if !s.hasEvenWidth { Button("Make line even") { model.editSelected("Even Line") { for i in $0.nodes.indices { $0.nodes[i].w = 1 } } } }
        }
        fillStyle(s)
        slider("Opacity", s.opacity, 0...1, { "\(Int(($0 * 100).rounded()))%" }) { $0.opacity = $1 }
        if s.nodes.count > 2 { Toggle("Closed path", isOn: Binding { s.isClosed } set: { v in model.editSelected("Closed Path") { $0.isClosed = v } }) }
    }

    @ViewBuilder private func fillStyle(_ s: VShape) -> some View {
        Picker("Fill", selection: Binding { s.fill == nil ? 0 : (s.fill?.end == nil ? 1 : 2) } set: { kind in
            let c = model.color
            model.editSelected("Fill") { shape in
                var f = shape.fill ?? VFill(color: c)
                f.end = kind == 2 ? (f.end ?? RGBA(r: f.color.r * 0.45, g: f.color.g * 0.45, b: f.color.b * 0.55)) : nil
                shape.fill = kind == 0 ? nil : f
            }
        }) {
            Text("No fill").tag(0)
            Text("Solid").tag(1)
            Text("Gradient").tag(2)
        }
        .pickerStyle(.segmented)
        if let fill = s.fill {
            color(fill.end == nil ? "Fill color" : "Starts as", fill.color) { $0.fill?.color = $1 }
            if let end = fill.end {
                color("Ends as", end) { $0.fill?.end = $1 }
                slider("Gradient angle", fill.angle, 0...360, { "\(Int($0.rounded()))°" }) { $0.fill?.angle = $1 }
            }
        }
    }

    @ViewBuilder private var morph: some View {
        let ease = model.activeExposure?.morph
        Toggle("Morph into next drawing", isOn: Binding { ease != nil } set: { model.setMorph($0 ? .easeInOut : nil) })
            .disabled(!model.canMorph)
        if let ease {
            LabeledContent("Timing") {
                Menu(ease.name) { ForEach(Ease.presets, id: \.name) { p in Button(p.name) { model.setMorph(p.ease) } } }
            }
        } else if !model.canMorph {
            Text("Needs another drawing straight after this one. Duplicate this drawing, reshape the copy, then turn this on.")
                .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Actions for picked shapes, points and pen paths.
struct VectorBar: View {
    let model: StudioModel

    var body: some View {
        if model.simplifying != nil || model.textEdit != nil {
            EmptyView()
        } else if let q = model.quickEdit {
            bar {
                if let i = model.selectedNode, i < q.shape.nodes.count { pointButtons(i, q.shape) } else { Text("Drag the points. Tap one for its curve.").font(.subheadline).foregroundStyle(Theme.dim).padding(.horizontal, 10) }
                Button("Cancel") { model.cancelQuickEdit() }.keyboardShortcut(.escape, modifiers: []).font(.subheadline).padding(.horizontal, 12).frame(height: 40)
                done { model.finishQuickEdit() }
            }
        } else if let pen = model.penShape {
            bar {
                IconButton(title: "Remove last point", symbol: "arrow.uturn.backward") { model.undoPenPoint() }
                if pen.nodes.count > 2 { text("Close path") { model.finishPen(closed: true) } }
                done { model.finishPen() }
            }
        } else if !model.selectedShapes.isEmpty {
            bar {
                if let i = model.selectedNode, let s = model.selectedShape, i < s.nodes.count {
                    pointButtons(i, s)
                } else {
                    if model.selectedShape?.text != nil { text("Edit Words") { model.openText() } } else { text("Simplify") { model.startSimplify() } }
                    IconButton(title: "Copy shape", symbol: "doc.on.doc") { model.copySelection() }
                    IconButton(title: "Cut shape", symbol: "scissors") { model.cutSelection() }
                    if model.selectedShape != nil {
                        IconButton(title: "Bring forward", symbol: "square.2.layers.3d.top.filled") { model.restackSelected(1) }
                        IconButton(title: "Send back", symbol: "square.2.layers.3d.bottom.filled") { model.restackSelected(-1) }
                    }
                    IconButton(title: "Duplicate shape", symbol: "plus.square.on.square") { model.duplicateSelectedShapes() }
                    IconButton(title: "Delete shape", symbol: "trash") { model.deleteSelectedShapes() }.keyboardShortcut(.delete, modifiers: [])
                }
                done { model.deselectShapes() }
            }
        } else if model.shapeDraft != nil && model.tool != .fill && !model.isPlaying && model.selection == nil {
            bar { Button("Edit Shape", systemImage: "point.topleft.down.to.point.bottomright.curvepath") { model.editDrawnShape() }.font(.subheadline).padding(.horizontal, 12).frame(height: 40) }
        }
    }

    @ViewBuilder private func pointButtons(_ i: Int, _ s: VShape) -> some View {
        text(s.nodes[i].isCorner ? "Smooth" : "Corner") { model.editPoints("Point Type") { if $0.nodes[i].isCorner { $0.smooth(i) } else { $0.sharpen(i) } } }
        IconButton(title: "Delete point", symbol: "trash") { model.deleteSelectedNode() }.keyboardShortcut(.delete, modifiers: [])
    }

    private func bar<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 2, content: content)
            .buttonStyle(PressStyle())
            .padding(5)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
            .shadow(color: .black.opacity(0.4), radius: 14, y: 5)
    }
    private func text(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action).font(.subheadline).padding(.horizontal, 12).frame(height: 40)
    }
    private func done(_ action: @escaping () -> Void) -> some View {
        Button("Done", action: action).keyboardShortcut(.return, modifiers: [])
            .fontWeight(.semibold).foregroundStyle(Theme.onAccent)
            .padding(.horizontal, 16).frame(height: 40)
            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 9))
    }
}
