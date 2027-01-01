import SwiftUI

/// Keys, values and timing for the active layer or the camera.
struct MotionPanel: View {
    @Bindable var model: StudioModel
    @State private var keepsShape = true
    @State private var channel = Channel.x

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Animate", selection: $model.editsCamera) {
                Text(model.activeGroup?.name ?? model.activeLayer?.name ?? "Layer").tag(false)
                Text("Camera").tag(true)
            }
            .pickerStyle(.segmented)
            if model.editsCamera && model.document.camera == nil { NewCamera(model: model) } else {
                if isCamera { CameraPicker(model: model) }
                controls
                if isCamera && model.document.moreCameras != nil { CameraCuts(model: model) }
            }
        }
        .font(.subheadline)
    }

    private var isCamera: Bool { model.motionTarget.isCamera }

    @ViewBuilder private var controls: some View {
        let motion = model.motion(of: model.motionTarget)
        let hasKey = motion.key(at: model.currentFrame) != nil
        HStack(spacing: 4) {
            IconButton(title: "Previous key", symbol: "chevron.left.2", size: 36) { model.jumpToKey(-1) }
            Button { model.toggleKey() } label: {
                Label(hasKey ? "Delete Key" : "Add Key", systemImage: hasKey ? "diamond.fill" : "diamond")
                    .fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 36)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(PressStyle())
            .keyboardShortcut("k", modifiers: [])
            IconButton(title: "Next key", symbol: "chevron.right.2", size: 36) { model.jumpToKey(1) }
        }
        if motion.isEmpty {
            Text(isCamera ? "Pick the Move tool and drag the camera's frame, or change a value below. Then go to another frame and move it again."
                          : model.activeGroupID != nil ? "Pick the Move tool and drag: everything in the group moves as one. Then go to another frame and move it again."
                          : "Pick the Move tool and drag the drawing, or change a value below. Then go to another frame and move it again.")
                .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
        }
        VStack(spacing: 6) { values }
        if motion.keys.count > 1 {
            timing(motion)
            Theme.line.frame(height: 1)
            LabeledContent("Graph") {
                Picker("Graph", selection: $channel) { ForEach(channels) { Text(title($0)).tag($0) } }
            }
            GraphEditor(model: model, motion: motion, channel: channel)
            Toggle("Move in arcs", isOn: Binding { motion.isCurved } set: { v in model.editMotion("Motion Path", of: model.motionTarget) { $0.isCurved = v } })
        }
        Toggle("Show path on canvas", isOn: $model.showsTrail)
        if isCamera { cameraOptions } else if motion.pivotX != nil {
            Button("Center pivot on drawing") {
                guard let c = model.drawingCenter() else { return }
                model.editMotion("Center Pivot", of: model.motionTarget) {
                    $0.setPivot(x: c.x, y: c.y, width: Double(model.document.width), height: Double(model.document.height))
                }
            }
        }
        if !motion.isEmpty {
            Button("Remove all keys", role: .destructive) { model.editMotion("Remove Keys", of: model.motionTarget) { $0.keys = [] } }
        }
    }

    private var channels: [Channel] { isCamera ? [.x, .y, .scaleX, .rotation] : Channel.allCases }
    private func title(_ c: Channel) -> String { isCamera && c == .scaleX ? "Zoom" : c.title }

    private func value(_ c: Channel) -> Binding<Double> {
        Binding { model.currentPose[keyPath: c.path] } set: { v in
            model.setPose { p in
                let old = p[keyPath: c.path]
                p[keyPath: c.path] = v
                guard old > 0 else { return }
                if isCamera && c == .scaleX { p.scaleY = v } else if keepsShape && c == .scaleX { p.scaleY *= v / old } else if keepsShape && c == .scaleY { p.scaleX *= v / old }
            }
        }
    }

    @ViewBuilder private var values: some View {
        let w = Double(model.document.width), h = Double(model.document.height)
        ForEach(channels) { c in
            switch c {
            case .x: row(c, -w...w) { "\(Int($0.rounded())) px" }
            case .y: row(c, -h...h) { "\(Int($0.rounded())) px" }
            case .scaleX, .scaleY: row(c, 0.05...4) { "\(Int(($0 * 100).rounded()))%" }
            case .rotation: row(c, -360...360) { "\(Int($0.rounded()))°" }
            case .opacity: row(c, 0...1) { "\(Int(($0 * 100).rounded()))%" }
            }
        }
        if !isCamera { Toggle("Keep proportions", isOn: $keepsShape) }
    }

    private func row(_ c: Channel, _ range: ClosedRange<Double>, _ format: @escaping (Double) -> String) -> some View {
        // One line each, so timing and the graph stay within reach in landscape.
        let v = value(c)
        return HStack(spacing: 8) {
            Text(title(c)).foregroundStyle(Theme.dim).frame(width: 58, alignment: .leading)
            Slider(value: Binding { min(max(v.wrappedValue, range.lowerBound), range.upperBound) } set: { v.wrappedValue = $0 }, in: range) { editing in
                if !editing { model.endLiveEdit("Change \(title(c))") }
            }
            .controlSize(.mini)
            .accessibilityLabel(title(c))
            Text(format(v.wrappedValue)).monospacedDigit().frame(width: 60, alignment: .trailing)
        }
        .font(.footnote)
        .frame(height: 24)
    }

    @ViewBuilder private func timing(_ motion: Motion) -> some View {
        Theme.line.frame(height: 1)
        if let key = motion.segmentStart(at: model.currentFrame), key.id != motion.keys.last?.id {
            LabeledContent("Timing to next key") {
                Menu(key.ease.name) {
                    ForEach(Ease.presets, id: \.name) { preset in Button(preset.name) { set(preset.ease, key.id) } }
                    Divider()
                    Button("Use for Every Key") { model.editMotion("Timing", of: model.motionTarget) { m in for i in m.keys.indices { m.keys[i].ease = key.ease } } }
                }
            }
            if key.ease.kind == .curve { EaseEditor(model: model, key: key) }
        } else {
            Text("Move the playhead between two keys to change the timing there.").font(.caption).foregroundStyle(Theme.dim)
        }
    }

    private func set(_ ease: Ease, _ id: UUID) {
        model.editMotion("Timing", of: model.motionTarget) { m in
            if let i = m.keys.firstIndex(where: { $0.id == id }) { m.keys[i].ease = ease }
        }
    }

    @ViewBuilder private var cameraOptions: some View {
        if let camera = model.document.camera(model.chosenCamera) {
            Toggle("Look through camera", isOn: $model.looksThroughCamera)
            Theme.line.frame(height: 1)
            LabeledSlider(title: "Handheld shake", value: Binding { camera.shake } set: { v in model.editCamera("Shake", live: true) { $0.shake = v } }, range: 0...120, curved: true,
                          format: { "\(Int($0.rounded())) px" }, onEnd: { model.endLiveEdit("Camera Shake") })
            if camera.shake > 0 {
                LabeledSlider(title: "Shake speed", value: Binding { camera.shakeSpeed } set: { v in model.editCamera("Shake", live: true) { $0.shakeSpeed = v } }, range: 0.5...20,
                              format: { String(format: "%.1f a second", $0) }, onEnd: { model.endLiveEdit("Camera Shake") })
            }
            LabeledContent("Picture size") { Text(verbatim: "\(camera.width) × \(camera.height)").monospacedDigit() }
            Button("Remove camera", role: .destructive) { model.removeCamera(model.chosenCamera) }
        }
    }
}

/// Which camera is being moved, and a way to add more.
private struct CameraPicker: View {
    let model: StudioModel
    @State private var renames = false
    @State private var name = ""

    var body: some View {
        let cameras = model.document.cameras
        HStack(spacing: 8) {
            if cameras.count > 1 {
                Menu {
                    ForEach(cameras, id: \.id) { c in
                        Button { model.activate(.camera(c.id)) } label: { if c.id == model.chosenCamera { Label(c.name, systemImage: "checkmark") } else { Text(c.name) } }
                    }
                    if model.chosenCamera != nil {
                        Divider()
                        Button("Rename…", systemImage: "pencil") { name = chosenName; renames = true }
                    }
                } label: {
                    HStack { Text(chosenName).fontWeight(.semibold); Spacer(); Image(systemName: "chevron.up.chevron.down").font(.caption) }
                        .padding(.horizontal, 12).frame(height: 36).background(Theme.raised, in: RoundedRectangle(cornerRadius: 9))
                }
                .accessibilityIdentifier("chooseCamera")
            }
            Button { model.addAnotherCamera() } label: {
                Label(cameras.count > 1 ? "Add" : "Add Another Camera", systemImage: "plus").fontWeight(.medium)
                    .frame(maxWidth: cameras.count > 1 ? nil : .infinity, minHeight: 36).padding(.horizontal, 12)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(PressStyle())
            .accessibilityIdentifier("addAnotherCamera")
        }
        .alert("Rename Camera", isPresented: $renames) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { if let id = model.chosenCamera { model.renameCamera(id, name) } }
        }
    }

    private var chosenName: String { model.document.cameras.first { $0.id == model.chosenCamera }?.name ?? "Camera" }
}

/// When the film changes from one camera to another.
private struct CameraCuts: View {
    let model: StudioModel

    private func name(_ id: UUID?) -> String { model.document.cameras.first { $0.id == id }?.name ?? "Camera" }
    private func title(_ glide: Int) -> String { glide == 0 ? "Cut" : "Glide \(glide) frame\(glide == 1 ? "" : "s")" }

    var body: some View {
        let cuts = model.document.usedCuts, chosen = model.chosenCamera
        let isLive = model.document.liveCamera(at: model.currentFrame) == chosen
        VStack(alignment: .leading, spacing: 10) {
            Theme.line.frame(height: 1)
            Text("Camera switches").fontWeight(.semibold)
            Button { model.switchCamera(to: chosen) } label: {
                Label(isLive ? "\(name(chosen)) is live here" : "Switch to \(name(chosen)) here", systemImage: isLive ? "video.fill" : "arrow.triangle.branch")
                    .fontWeight(.medium).frame(maxWidth: .infinity, minHeight: 36)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(PressStyle()).disabled(isLive)
            .accessibilityIdentifier("switchHere")
            if cuts.isEmpty {
                Text("Your film starts with Camera 1. Go to a frame, choose another camera, and switch to it there.")
                    .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(cuts) { cut in
                HStack(spacing: 8) {
                    Button { model.stop(); model.go(to: cut.frame) } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(name(cut.camera)).lineLimit(1)
                            Text(verbatim: "From frame \(cut.frame + 1)").font(.caption).foregroundStyle(Theme.dim).monospacedDigit()
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    Menu(title(cut.glide)) {
                        ForEach(Array(Set([0, 6, 12, 24, 48, cut.glide])).sorted(), id: \.self) { n in Button(title(n)) { model.editCut(cut.id, "Camera Switch") { $0.glide = n } } }
                    }
                    .font(.footnote)
                    IconButton(title: "Remove switch at frame \(cut.frame + 1)", symbol: "xmark", size: 30) { model.removeCut(cut.id) }
                }
            }
        }
    }
}

private struct NewCamera: View {
    let model: StudioModel
    @State private var choice = 0

    /// Common sizes that fit on this canvas, plus the canvas itself.
    private var sizes: [(Int, Int)] {
        let w = model.document.width, h = model.document.height
        return [(w, h)] + [(3840, 2160), (1920, 1080), (1280, 720), (1080, 1920), (1080, 1080)].filter { $0.0 <= w && $0.1 <= h && ($0.0, $0.1) != (w, h) }
    }

    var body: some View {
        Text("A camera pans, zooms and turns over the whole canvas. Your film then shows and exports only what it sees.")
            .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
        LabeledContent("Picture size") {
            Picker("Picture size", selection: $choice) {
                ForEach(sizes.indices, id: \.self) { Text(verbatim: "\(sizes[$0].0) × \(sizes[$0].1)").tag($0) }
            }
        }
        Button { model.addCamera(width: sizes[choice].0, height: sizes[choice].1) } label: {
            Text("Add Camera").fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 40)
                .foregroundStyle(Theme.onAccent).background(Theme.accent, in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(PressStyle())
    }
}

/// Drag the two handles to shape how a move speeds up and slows down.
private struct EaseEditor: View {
    let model: StudioModel
    let key: Keyframe
    @State private var second = false
    @State private var isDragging = false

    // Shows from -0.75 to 1.75 so overshoot has room.
    private func point(_ x: Double, _ y: Double, _ s: CGSize) -> CGPoint { CGPoint(x: 14 + x * (s.width - 28), y: s.height * (1.75 - y) / 2.5) }

    var body: some View {
        GeometryReader { g in
            Canvas { context, size in
                let a = point(0, 0, size), b = point(1, 1, size), e = key.ease
                let h1 = point(e.x1, e.y1, size), h2 = point(e.x2, e.y2, size)
                context.stroke(Path(CGRect(x: a.x, y: b.y, width: b.x - a.x, height: a.y - b.y)), with: .color(.white.opacity(0.14)))
                context.stroke(Path { $0.move(to: a); $0.addLine(to: h1); $0.move(to: b); $0.addLine(to: h2) }, with: .color(Theme.dim), lineWidth: 1)
                context.stroke(Path { $0.move(to: a); $0.addCurve(to: b, control1: h1, control2: h2) }, with: .color(Theme.accent), lineWidth: 2.5)
                for h in [h1, h2] { context.fill(Path(ellipseIn: CGRect(x: h.x - 7, y: h.y - 7, width: 14, height: 14)), with: .color(.white)) }
            }
            .contentShape(Rectangle())
            .highPriorityGesture(DragGesture(minimumDistance: 0)
                .onChanged { d in
                    let e = key.ease
                    if !isDragging {
                        let h1 = point(e.x1, e.y1, g.size), h2 = point(e.x2, e.y2, g.size)
                        second = hypot(h2.x - d.startLocation.x, h2.y - d.startLocation.y) < hypot(h1.x - d.startLocation.x, h1.y - d.startLocation.y)
                        isDragging = true
                    }
                    let x = min(max(Double((d.location.x - 14) / (g.size.width - 28)), 0), 1)
                    let y = min(max(1.75 - Double(d.location.y / g.size.height) * 2.5, -0.7), 1.7)
                    model.editMotion("Timing", of: model.motionTarget, live: true) { m in
                        guard let i = m.keys.firstIndex(where: { $0.id == key.id }) else { return }
                        if second { m.keys[i].ease.x2 = x; m.keys[i].ease.y2 = y } else { m.keys[i].ease.x1 = x; m.keys[i].ease.y1 = y }
                    }
                }
                .onEnded { _ in
                    isDragging = false
                    model.endLiveEdit("Timing")
                })
        }
        .frame(height: 170)
        .background(Theme.backdrop, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement()
        .accessibilityLabel("Timing curve")
        .accessibilityValue(key.ease.name)
    }
}

/// One value over time. Drag a key up or down to change it, sideways to retime it.
private struct GraphEditor: View {
    let model: StudioModel
    let motion: Motion
    let channel: Channel
    @State private var held: UUID?
    /// Frozen during a drag so the graph doesn't rescale under the finger.
    @State private var frozen: (low: Double, high: Double)?

    private var frames: (first: Int, last: Int) { (motion.keys.first!.frame, max(motion.keys.last!.frame, motion.keys.first!.frame + 1)) }

    private var span: (low: Double, high: Double) {
        if let frozen { return frozen }
        let f = frames
        let step = max(1, (f.last - f.first) / 200)
        let v = stride(from: f.first, through: f.last, by: step).map { motion.pose(at: Double($0))[keyPath: channel.path] } + motion.keys.map { $0.pose[keyPath: channel.path] }
        let lo = v.min()!, hi = v.max()!
        let least: Double
        switch channel {
        case .x, .y: least = 20
        case .rotation: least = 10
        case .scaleX, .scaleY, .opacity: least = 0.2
        }
        let pad = max((hi - lo) * 0.18, least / 2)
        return (lo - pad, hi + pad)
    }

    private func point(_ frame: Double, _ value: Double, _ s: CGSize) -> CGPoint {
        let f = frames, v = span
        return CGPoint(x: 12 + (frame - Double(f.first)) / Double(f.last - f.first) * (s.width - 24), y: s.height * (v.high - value) / (v.high - v.low))
    }

    var body: some View {
        GeometryReader { g in
            Canvas { context, size in
                let f = frames, v = span
                if v.low < 0 && v.high > 0 {
                    let y = point(0, 0, size).y
                    context.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) }, with: .color(.white.opacity(0.16)))
                }
                if model.currentFrame >= f.first && model.currentFrame <= f.last {
                    let x = point(Double(model.currentFrame), 0, size).x
                    context.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: size.height)) }, with: .color(Theme.playhead), lineWidth: 1.5)
                }
                let steps = 160
                context.stroke(Path { p in
                    for i in 0...steps {
                        let at = Double(f.first) + Double(f.last - f.first) * Double(i) / Double(steps)
                        let q = point(at, motion.pose(at: at)[keyPath: channel.path], size)
                        if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
                    }
                }, with: .color(Theme.accent), lineWidth: 2)
                for k in motion.keys {
                    let q = point(Double(k.frame), k.pose[keyPath: channel.path], size)
                    context.fill(Path(ellipseIn: CGRect(x: q.x - 6, y: q.y - 6, width: 12, height: 12)), with: .color(k.id == held ? Theme.accent : .white))
                }
            }
            .contentShape(Rectangle())
            .highPriorityGesture(DragGesture(minimumDistance: 0)
                .onChanged { d in
                    if held == nil {
                        frozen = span
                        func away(_ k: Keyframe) -> CGFloat {
                            let q = point(Double(k.frame), k.pose[keyPath: channel.path], g.size)
                            return hypot(q.x - d.startLocation.x, q.y - d.startLocation.y)
                        }
                        guard let k = motion.keys.min(by: { away($0) < away($1) }), away(k) < 30 else { return }
                        held = k.id
                        model.go(to: k.frame)
                    }
                    guard let held, let v = frozen, hypot(d.translation.width, d.translation.height) > 2 else { return }
                    let value = v.high - Double(d.location.y / g.size.height) * (v.high - v.low)
                    let isCamera = model.motionTarget.isCamera
                    model.editMotion("Graph", of: model.motionTarget, live: true) { m in
                        guard let i = m.keys.firstIndex(where: { $0.id == held }) else { return }
                        m.keys[i].pose[keyPath: channel.path] = channel.clamp(value)
                        if isCamera && channel == .scaleX { m.keys[i].pose.scaleY = m.keys[i].pose.scaleX }
                        // End keys set the graph's width, so only inner keys slide sideways here.
                        guard i > 0, i < m.keys.count - 1 else { return }
                        let f = frames
                        let to = f.first + Int((Double((d.location.x - 12) / (g.size.width - 24)) * Double(f.last - f.first)).rounded())
                        m.move(held, to: min(max(to, m.keys[i - 1].frame + 1), m.keys[i + 1].frame - 1))
                    }
                }
                .onEnded { _ in
                    held = nil
                    frozen = nil
                    model.endLiveEdit("Graph")
                })
        }
        .frame(height: 150)
        .background(Theme.backdrop, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement()
        .accessibilityLabel("\(channel.title) graph")
    }
}
