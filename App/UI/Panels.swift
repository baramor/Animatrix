import PhotosUI
import SwiftUI

// MARK: Color

struct ColorPanel: View {
    @Bindable var model: StudioModel
    /// Kept here so hue survives when a color passes through gray or black.
    @State private var hsb = SIMD3<Double>(0, 0, 0)
    @State private var hex = ""

    private func pull() {
        hex = model.color.hex
        guard RGBA(h: hsb.x, s: hsb.y, b: hsb.z).hex != model.color.hex else { return }
        let c = model.color.hsb
        hsb = SIMD3(c.s == 0 ? hsb.x : c.h, c.s, c.b)
    }
    private func push() { model.color = RGBA(h: min(hsb.x, 0.9999), s: hsb.y, b: hsb.z) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            GeometryReader { g in
                ZStack(alignment: .topLeading) {
                    Color(RGBA(h: hsb.x, s: 1, b: 1))
                    LinearGradient(colors: [.white, .white.opacity(0)], startPoint: .leading, endPoint: .trailing)
                    LinearGradient(colors: [.black.opacity(0), .black], startPoint: .top, endPoint: .bottom)
                    knob.position(x: hsb.y * g.size.width, y: (1 - hsb.z) * g.size.height)
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged {
                    hsb.y = min(max($0.location.x / g.size.width, 0), 1)
                    hsb.z = 1 - min(max($0.location.y / g.size.height, 0), 1)
                    push()
                })
            }
            .frame(height: 170)
            .accessibilityLabel("Saturation and brightness")

            GeometryReader { g in
                ZStack {
                    LinearGradient(colors: (0...6).map { Color(RGBA(h: Double($0 % 6) / 6, s: 1, b: 1)) }, startPoint: .leading, endPoint: .trailing)
                        .clipShape(Capsule())
                    knob.position(x: hsb.x * g.size.width, y: g.size.height / 2)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged {
                    hsb.x = min(max($0.location.x / g.size.width, 0), 1)
                    push()
                })
            }
            .frame(height: 22)
            .accessibilityLabel("Hue")

            HStack {
                RoundedRectangle(cornerRadius: 8).fill(Color(model.color)).frame(height: 36)
                TextField("Hex", text: $hex)
                    .font(.system(.callout, design: .monospaced))
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 10).frame(width: 104, height: 36)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
                    .onSubmit { if let c = RGBA(hex: hex) { model.color = c } else { hex = model.color.hex } }
            }
            FilmColors(model: model)
            if !model.recentColors.isEmpty {
                Text("Recent").font(.footnote).foregroundStyle(Theme.dim)
                grid(model.recentColors) { _ in }
            }
            HStack {
                Text("Swatches").font(.footnote).foregroundStyle(Theme.dim)
                Spacer()
                IconButton(title: "Add this color", symbol: "plus", size: 30) {
                    if !model.swatches.contains(model.color) { model.swatches.append(model.color) }
                }
            }
            grid(model.swatches) { c in
                Button("Remove Swatch", systemImage: "trash", role: .destructive) { model.swatches.removeAll { $0 == c } }
            }
        }
        .onAppear(perform: pull)
        .onChange(of: model.color) { pull() }
    }

    private var knob: some View {
        Circle().strokeBorder(.white, lineWidth: 3).frame(width: 22, height: 22).shadow(color: .black.opacity(0.6), radius: 2)
    }

    private func grid<Menu: View>(_ colors: [RGBA], @ViewBuilder menu: @escaping (RGBA) -> Menu) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 7), spacing: 5) {
            ForEach(colors, id: \.self) { c in
                Button { model.color = c } label: {
                    RoundedRectangle(cornerRadius: 7).fill(Color(c)).frame(height: 32)
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(c == model.color ? Theme.accent : Theme.line, lineWidth: c == model.color ? 2.5 : 1))
                }
                .buttonStyle(PressStyle())
                .contextMenu { menu(c) }
                .accessibilityLabel("Color \(c.hex)")
            }
        }
    }
}

// MARK: Brushes

struct BrushPanel: View {
    @Bindable var model: StudioModel
    @State private var tips = BrushTips.names()
    @State private var picked: PhotosPickerItem?
    @State private var isPickingPhoto = false
    @State private var isPickingFile = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.isErasing {
                Text("Eraser").font(.headline)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                    ForEach(model.brushes) { b in
                        Button {
                            model.brushID = b.id
                            if model.tool.shape == nil { model.tool = .brush }
                        } label: {
                            VStack(spacing: 5) {
                                Image(systemName: b.symbol).font(.system(size: 18))
                                Text(b.name).font(.caption2).lineLimit(1).minimumScaleFactor(0.8)
                            }
                            .frame(maxWidth: .infinity, minHeight: 56)
                            .foregroundStyle(model.brushID == b.id ? Theme.onAccent : Theme.text)
                            .background(model.brushID == b.id ? Theme.accent : Theme.raised, in: RoundedRectangle(cornerRadius: 9))
                        }
                        .buttonStyle(PressStyle())
                    }
                }
                TextField("Brush name", text: $model.brush.name)
                    .padding(.horizontal, 10).frame(height: 36)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
            }
            HStack {
                if !model.isErasing { Button("Duplicate") { model.addBrushCopy() } }
                Spacer()
                if model.isPreset(model.brush) {
                    Button("Reset") { model.resetBrush() }
                } else {
                    Button("Delete", role: .destructive) { model.deleteBrush(model.brushID) }
                }
            }
            .font(.footnote.weight(.medium))

            if !model.brush.isPixel {
                group("Tip") {
                    tipPicker
                    if model.brush.tip == nil { LabeledSlider(title: "Hardness", value: $model.brush.hardness) }
                    LabeledSlider(title: "Roundness", value: $model.brush.roundness, range: 0.1...1)
                    LabeledSlider(title: "Spacing", value: $model.brush.spacing, range: 0.02...1.5)
                    LabeledSlider(title: model.brush.kind == nil ? "Flow" : "Strength", value: $model.brush.flow, range: 0.02...1)
                    LabeledContent("Angle") {
                        Picker("Angle", selection: $model.brush.angle) {
                            Text("Fixed").tag(Brush.Angle.fixed)
                            Text("Follows stroke").tag(Brush.Angle.followsStroke)
                            Text("Follows pencil").tag(Brush.Angle.followsPencil)
                            Text("Random").tag(Brush.Angle.random)
                        }
                    }
                    .font(.footnote)
                }
                group("Pressure and tilt") {
                    LabeledSlider(title: "Pressure to size", value: $model.brush.pressureSize)
                    LabeledSlider(title: "Pressure to flow", value: $model.brush.pressureFlow)
                    LabeledSlider(title: "Tilt to size", value: $model.brush.tiltSize, range: 0...5)
                    LabeledSlider(title: "Tilt to flow", value: $model.brush.tiltFlow)
                }
                if model.brush.kind == nil { group("Texture") {
                    LabeledSlider(title: "Paper grain", value: $model.brush.grain)
                    LabeledSlider(title: "Grain size", value: $model.brush.grainScale, range: 0.5...8) { String(format: "%.1f px", $0) }
                    LabeledSlider(title: "Wet edge", value: $model.brush.wetEdge)
                    LabeledSlider(title: "Scatter", value: $model.brush.scatter, range: 0...2)
                    LabeledSlider(title: "Size variation", value: $model.brush.sizeJitter)
                    LabeledSlider(title: "Flow variation", value: $model.brush.flowJitter)
                } }
            }
            group("Line") { LabeledSlider(title: "Stabilization", value: $model.brush.stabilization, range: 0...0.95) }
        }
        .photosPicker(isPresented: $isPickingPhoto, selection: $picked, matching: .images)
        .fileImporter(isPresented: $isPickingFile, allowedContentTypes: [.image]) { result in
            switch result {
            case .success(let url):
                let scoped = url.startAccessingSecurityScopedResource()
                use((try? Data(contentsOf: url)))
                if scoped { url.stopAccessingSecurityScopedResource() }
            case .failure(let error): model.show(error.localizedDescription)
            }
        }
        .onChange(of: picked) { _, item in
            guard let item else { return }
            Task {
                use(try? await item.loadTransferable(type: Data.self))
                picked = nil
            }
        }
    }

    private func use(_ data: Data?) {
        guard let image = data.flatMap({ UIImage(data: $0) }) else { model.show("That picture couldn't be read."); return }
        // Redrawing applies the photo's rotation.
        let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale), k = min(1, 1024 / max(size.width, size.height))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = CGSize(width: max(1, size.width * k), height: max(1, size.height * k))
        guard let flat = UIGraphicsImageRenderer(size: small, format: format).image(actions: { _ in image.draw(in: CGRect(origin: .zero, size: small)) }).cgImage else { return }
        model.useTip(flat)
        tips = BrushTips.names()
    }

    private var tipPicker: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5), spacing: 6) {
            tipButton(nil, "Round tip")
            ForEach(tips, id: \.self) { name in
                tipButton(name, ["builtin.splatter": "Splatter tip", "builtin.bristles": "Bristle tip", "builtin.leaf": "Leaf tip"][name] ?? "Your tip")
                    .contextMenu {
                        if !name.hasPrefix("builtin.") {
                            Button("Delete Tip", systemImage: "trash", role: .destructive) {
                                BrushTips.delete(name)
                                for i in model.brushes.indices where model.brushes[i].tip == name { model.brushes[i].tip = nil }
                                if model.eraser.tip == name { model.eraser.tip = nil }
                                tips = BrushTips.names()
                            }
                        }
                    }
            }
            Menu {
                Button("From a Photo", systemImage: "photo") { isPickingPhoto = true }
                Button("From a File", systemImage: "folder") { isPickingFile = true }
                Button("From This Drawing", systemImage: "scribble") { model.tipFromDrawing(); tips = BrushTips.names() }
            } label: {
                Image(systemName: "plus").frame(maxWidth: .infinity, minHeight: 44).foregroundStyle(Theme.text)
                    .background(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.dim.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            }
            .accessibilityLabel("Add brush tip")
        }
    }

    private func tipButton(_ name: String?, _ label: String) -> some View {
        let isOn = model.brush.tip == name
        return Button { model.brush.tip = name } label: {
            ZStack {
                if let name, let p = BrushTips.picture(name) { Image(uiImage: p).resizable().scaledToFit().padding(5) } else { Circle().fill(.white).padding(9) }
            }
            .frame(maxWidth: .infinity).frame(height: 44)
            .background(isOn ? Theme.accent.opacity(0.35) : Theme.raised, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isOn ? Theme.accent : .clear, lineWidth: 2))
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Theme.line.frame(height: 1)
            Text(title).font(.subheadline.weight(.semibold))
            content()
        }
    }
}

// MARK: Layers

struct LayersPanel: View {
    let model: StudioModel
    @State private var showsLibrary = false
    @State private var showsTrace = false
    @State private var showsCarry = false
    @State private var isPickingVideo = false
    @State private var isPickingMovie = false
    @State private var movie: PhotosPickerItem?
    @State private var video: PickedVideo?
    @State private var isPickingPhoto = false
    @State private var isPickingFile = false
    @State private var photo: PhotosPickerItem?
    @State private var renaming: UUID?
    @State private var name = ""
    /// Layers being gathered into a group, or nil when not grouping.
    @State private var gathering: Set<UUID>?

    private var atTop: Bool { model.activeGroupID == nil ? model.activeLayerIndex == model.document.layers.count - 1 && model.activeLayer?.group == nil : model.document.layers.last?.group == model.activeGroupID }
    private var atBottom: Bool { model.activeGroupID == nil ? model.activeLayerIndex == 0 && model.activeLayer?.group == nil : model.document.layers.first?.group == model.activeGroupID }
    private func moveActive(_ step: Int) { if let g = model.activeGroupID { model.moveGroup(g, by: step) } else { model.moveLayer(model.activeLayerID, by: step) } }

    var body: some View {
        VStack(spacing: 6) {
            ForEach(model.document.rows) { r in
                switch r {
                case .group(let g): groupRow(g)
                case .layer(let l): row(l).padding(.leading, l.group == nil ? 0 : 18)
                }
            }
            if let g = gathering { gatherBar(g) } else { HStack(spacing: 2) {
                Menu {
                    Button("Painted Layer", systemImage: "paintbrush.pointed") { model.addLayer() }
                    Button("Vector Layer", systemImage: "square.on.circle") { model.addLayer(vector: true) }
                    Divider()
                    Button("Photo", systemImage: "photo") { isPickingPhoto = true }
                    Button("Picture File", systemImage: "folder") { isPickingFile = true }
                    Button("Video to Draw Over", systemImage: "film") { isPickingVideo = true }
                    Button("Video File", systemImage: "film.stack") { isPickingMovie = true }
                    Divider()
                    Button("From Library", systemImage: "books.vertical") { showsLibrary = true }
                } label: {
                    Image(systemName: "plus").font(.system(size: 17, weight: .medium)).foregroundStyle(Theme.text).frame(width: 40, height: 40).contentShape(Rectangle())
                }
                .accessibilityLabel("Add layer")
                IconButton(title: model.activeGroupID == nil ? "Duplicate layer" : "Duplicate group", symbol: "plus.square.on.square") {
                    if let g = model.activeGroupID { model.duplicateGroup(g) } else { model.duplicateLayer(model.activeLayerID) }
                }
                IconButton(title: "Group layers", symbol: "folder.badge.plus") { model.smoothly { gathering = model.activeLayer.map { $0.group == nil ? [$0.id] : [] } ?? [] } }
                IconButton(title: "Move layer up", symbol: "arrow.up") { moveActive(1) }.disabled(atTop)
                IconButton(title: "Move layer down", symbol: "arrow.down") { moveActive(-1) }.disabled(atBottom)
                Spacer()
                IconButton(title: model.activeGroupID == nil ? "Delete layer" : "Delete group", symbol: "trash") {
                    if let g = model.activeGroupID { model.deleteGroup(g) } else { model.deleteLayer(model.activeLayerID) }
                }
                .disabled(model.document.layers.count < 2)
            } }
            if gathering == nil { if let g = model.activeGroup { groupDetails(g) } else if let layer = model.activeLayer { details(layer) } }
        }
        .sheet(isPresented: $showsLibrary) { LibraryView(model: model).tint(Theme.accent) }
        .sheet(isPresented: $showsTrace) { TraceView(model: model).tint(Theme.accent) }
        .sheet(isPresented: $showsCarry) { CarryView(model: model).tint(Theme.accent) }
        .sheet(item: $video) { VideoView(model: model, video: $0).tint(Theme.accent) }
        .modifier(VideoPickers(model: model, isPickingVideo: $isPickingVideo, isPickingMovie: $isPickingMovie, movie: $movie, video: $video))
        .photosPicker(isPresented: $isPickingPhoto, selection: $photo, matching: .images)
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task {
                model.addPicture(data: try? await item.loadTransferable(type: Data.self), name: "Photo")
                photo = nil
            }
        }
        .fileImporter(isPresented: $isPickingFile, allowedContentTypes: [.image]) { result in
            switch result {
            case .success(let url):
                let scoped = url.startAccessingSecurityScopedResource()
                model.addPicture(data: try? Data(contentsOf: url), name: url.deletingPathExtension().lastPathComponent)
                if scoped { url.stopAccessingSecurityScopedResource() }
            case .failure(let error): model.show(error.localizedDescription)
            }
        }
        .alert(renaming.flatMap { model.document.group($0) } == nil ? "Rename Layer" : "Rename Group", isPresented: Binding { renaming != nil } set: { if !$0 { renaming = nil } }) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                let n = name.trimmingCharacters(in: .whitespaces)
                if let id = renaming, !n.isEmpty {
                    if model.document.group(id) != nil { model.editGroup(id, "Rename Group") { $0.name = n } } else { model.editLayer(id, "Rename Layer") { $0.name = n } }
                }
            }
        }
    }

    private func row(_ layer: AnimLayer) -> some View {
        let isPicked = gathering?.contains(layer.id), isActive = isPicked ?? (layer.id == model.activeLayerID && model.activeGroupID == nil)
        return HStack(spacing: 8) {
            if let isPicked { Image(systemName: isPicked ? "checkmark.circle.fill" : "circle").foregroundStyle(isPicked ? Theme.accent : Theme.dim).accessibilityHidden(true) }
            if layer.mask != nil { Image(systemName: "theatermasks").font(.caption).foregroundStyle(layer.mask?.isOn == true ? Theme.accent : Theme.dim).accessibilityLabel("Has a mask") }
            if layer.isClipped { Image(systemName: "arrow.turn.left.down").font(.caption).foregroundStyle(Theme.accent).accessibilityLabel("Clipped") }
            RoundedRectangle(cornerRadius: 2).fill(Theme.labels[min(layer.label, Theme.labels.count - 1)]).frame(width: 4, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(layer.name).font(.subheadline).lineLimit(1)
                Text((layer.isVector ? "Vector, " : (layer.isVideo ? "Video, " : "")) + (layer.isGuide == true ? "Guide, " : "") + "\(layer.blend.title), \(Int((layer.opacity * 100).rounded()))%").font(.caption2).foregroundStyle(Theme.dim).monospacedDigit()
            }
            Spacer(minLength: 0)
            IconButton(title: layer.isLocked ? "Unlock \(layer.name)" : "Lock \(layer.name)", symbol: layer.isLocked ? "lock.fill" : "lock.open", size: 32) {
                model.editLayer(layer.id, "Lock Layer") { $0.isLocked.toggle() }
            }
            .opacity(layer.isLocked ? 1 : 0.45)
            IconButton(title: layer.isVisible ? "Hide \(layer.name)" : "Show \(layer.name)", symbol: layer.isVisible ? "eye" : "eye.slash", size: 32) {
                model.editLayer(layer.id, "Show or Hide Layer") { $0.isVisible.toggle() }
            }
        }
        .padding(.leading, 10).padding(.trailing, 4)
        .frame(height: 46)
        .background(isActive ? Theme.accent.opacity(0.2) : Theme.raised.opacity(0.6), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(isActive ? Theme.accent : .clear, lineWidth: 1.5))
        .contentShape(Rectangle())
        .opacity(model.document.isShown(layer) ? 1 : 0.55)
        .onTapGesture {
            guard var g = gathering else { model.activate(layer.id); return }
            // Colors come with their lines.
            let lines = layer.colors ?? layer.id, both = Set(model.document.layers.filter { $0.id == lines || $0.colors == lines }.map(\.id))
            if g.contains(layer.id) { g.subtract(both) } else { g.formUnion(both) }
            gathering = g
        }
        .contextMenu {
            GroupMenu(model: model, layer: layer)
            Button("Rename", systemImage: "pencil") { name = layer.name; renaming = layer.id }
            Button("Duplicate", systemImage: "plus.square.on.square") { model.duplicateLayer(layer.id) }
            Button("Delete", systemImage: "trash", role: .destructive) { model.deleteLayer(layer.id) }
        }
    }

    private func gatherBar(_ g: Set<UUID>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Tap the layers that belong together.").font(.caption).foregroundStyle(Theme.dim)
            HStack(spacing: 8) {
                Button { model.smoothly { gathering = nil } } label: {
                    Text("Cancel").frame(maxWidth: .infinity, minHeight: 40).background(Theme.raised, in: RoundedRectangle(cornerRadius: 9))
                }
                Button {
                    gathering = nil
                    model.makeGroup(g)
                } label: {
                    Label(g.count < 2 ? "Group" : "Group \(g.count) Layers", systemImage: "folder").fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 40)
                        .foregroundStyle(g.isEmpty ? Theme.dim : Theme.onAccent).background(g.isEmpty ? Theme.raised : Theme.accent, in: RoundedRectangle(cornerRadius: 9))
                }
                .disabled(g.isEmpty)
                .accessibilityIdentifier("makeGroup")
            }
            .buttonStyle(PressStyle())
        }
        .font(.subheadline)
        .padding(.vertical, 4)
    }

    private func groupRow(_ g: LayerGroup) -> some View {
        let isActive = g.id == model.activeGroupID && gathering == nil, count = model.document.members(of: g.id).count
        return HStack(spacing: 6) {
            Button { model.toggleOpen(g.id) } label: {
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.dim)
                    .rotationEffect(.degrees(g.isOpen ? 90 : 0)).frame(width: 30, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel(g.isOpen ? "Close \(g.name) list" : "Open \(g.name) list")
            Image(systemName: g.isOpen ? "folder" : "folder.fill").foregroundStyle(g.label == 0 ? Theme.accent : Theme.labels[min(g.label, Theme.labels.count - 1)])
            VStack(alignment: .leading, spacing: 1) {
                Text(g.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text("\(count) layer\(count == 1 ? "" : "s"), \(Int((g.opacity * 100).rounded()))%").font(.caption2).foregroundStyle(Theme.dim).monospacedDigit()
            }
            Spacer(minLength: 0)
            IconButton(title: g.isLocked ? "Unlock \(g.name)" : "Lock \(g.name)", symbol: g.isLocked ? "lock.fill" : "lock.open", size: 32) {
                model.editGroup(g.id, "Lock Group") { $0.isLocked.toggle() }
            }
            .opacity(g.isLocked ? 1 : 0.45)
            IconButton(title: g.isVisible ? "Hide \(g.name)" : "Show \(g.name)", symbol: g.isVisible ? "eye" : "eye.slash", size: 32) {
                model.editGroup(g.id, "Show or Hide Group") { $0.isVisible.toggle() }
            }
        }
        .padding(.leading, 2).padding(.trailing, 4)
        .frame(height: 46)
        .background(isActive ? Theme.accent.opacity(0.2) : Theme.raised, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(isActive ? Theme.accent : .clear, lineWidth: 1.5))
        .contentShape(Rectangle())
        .onTapGesture { if gathering == nil { model.activate(MotionTarget.group(g.id)) } }
        .contextMenu {
            Button("Rename", systemImage: "pencil") { name = g.name; renaming = g.id }
            Button("Duplicate Group", systemImage: "plus.square.on.square") { model.duplicateGroup(g.id) }
            Button("Ungroup", systemImage: "folder.badge.minus") { model.ungroup(g.id) }
            Button("Delete Group and Layers", systemImage: "trash", role: .destructive) { model.deleteGroup(g.id) }
        }
    }

    private func groupDetails(_ g: LayerGroup) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Theme.line.frame(height: 1)
            LabeledSlider(title: "Opacity", value: Binding { g.opacity } set: { v in model.editLive { $0.editGroup(g.id) { $0.opacity = v } } }) { "\(Int(($0 * 100).rounded()))%" } onEnd: {
                model.endLiveEdit("Group Opacity")
            }
            LabeledContent("Blend") {
                Picker("Blend", selection: Binding { g.blend } set: { b in model.editGroup(g.id, "Blend Mode") { $0.blend = b } }) {
                    ForEach(BlendMode.allCases) { Text($0.title).tag($0) }
                }
            }
            LabeledContent("Label") {
                Picker("Label", selection: Binding { g.label } set: { n in model.editGroup(g.id, "Group Label") { $0.label = n } }) {
                    ForEach(Theme.labelNames.indices, id: \.self) { Text(Theme.labelNames[$0]).tag($0) }
                }
            }
            Text("The Move tool and the Motion, Effects and Rig panels now work on the whole group. Tap a layer to work on just that one.")
                .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            Theme.line.frame(height: 1)
            Button("Rename", systemImage: "pencil") { name = g.name; renaming = g.id }
            Button("Ungroup", systemImage: "folder.badge.minus") { model.ungroup(g.id) }
            Button("Library", systemImage: "books.vertical") { showsLibrary = true }
        }
        .font(.footnote)
    }

    private func details(_ layer: AnimLayer) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Theme.line.frame(height: 1)
            if layer.follows != nil && !layer.isVector { carryButton("Carry Forward", isMain: true) }
            LabeledSlider(title: "Opacity", value: Binding { layer.opacity } set: { model.setOpacity($0, of: layer.id) }) { "\(Int(($0 * 100).rounded()))%" } onEnd: {
                model.endLiveEdit("Layer Opacity")
            }
            LabeledContent("Blend") {
                Picker("Blend", selection: Binding { layer.blend } set: { b in model.editLayer(layer.id, "Blend Mode") { $0.blend = b } }) {
                    ForEach(BlendMode.allCases) { Text($0.title).tag($0) }
                }
            }
            LabeledContent("Label") {
                Picker("Label", selection: Binding { layer.label } set: { n in model.editLayer(layer.id, "Layer Label") { $0.label = n } }) {
                    ForEach(Theme.labelNames.indices, id: \.self) { Text(Theme.labelNames[$0]).tag($0) }
                }
            }
            Toggle("Clip to layer below", isOn: Binding { layer.isClipped } set: { v in model.editLayer(layer.id, "Clip Layer") { $0.isClipped = v } })
                .disabled(model.activeLayerIndex == 0)
            Toggle("Guide, not in the finished film", isOn: Binding { layer.isGuide == true } set: { v in model.editLayer(layer.id, "Guide Layer") { $0.isGuide = v ? true : nil } })
            if !layer.isVector && !layer.isVideo { Toggle("Paint only on existing paint", isOn: Binding { layer.alphaLock } set: { v in model.editLayer(layer.id, "Alpha Lock") { $0.alphaLock = v } }) }
            maskControls(layer)
            Theme.line.frame(height: 1)
            if !layer.isVideo && layer.follows == nil && layer.colors == nil {
                Button("Add Details Layer", systemImage: "sparkles.rectangle.stack") { model.addDetailsLayer() }
                if !layer.isVector && model.carryBase != nil { Button("Carry Details Forward", systemImage: "arrow.forward.to.line") { showsCarry = true } }
            }
            if !layer.isVector && !layer.isVideo { Button("Trace to Shapes", systemImage: "scribble.variable") { showsTrace = true } }
            Button("Library", systemImage: "books.vertical") { showsLibrary = true }
            Button("Rename", systemImage: "pencil") { name = layer.name; renaming = layer.id }
        }
        .font(.footnote)
    }
}

/// Ways in and out of groups, for a layer's menu.
struct GroupMenu: View {
    let model: StudioModel
    let layer: AnimLayer

    var body: some View {
        let others = model.document.allGroups.filter { $0.id != layer.group }
        if others.isEmpty { Button("Put in a New Group", systemImage: "folder.badge.plus") { model.makeGroup([layer.id]) } } else {
            Menu("Move to Group", systemImage: "folder") {
                ForEach(others) { g in Button(g.name) { model.put(layer.id, in: g.id) } }
                Divider()
                Button("New Group", systemImage: "folder.badge.plus") { model.makeGroup([layer.id]) }
            }
        }
        if layer.group != nil { Button("Take Out of Group", systemImage: "folder.badge.minus") { model.put(layer.id, in: nil) } }
    }
}

/// Photos and Files, for videos.
private struct VideoPickers: ViewModifier {
    let model: StudioModel
    @Binding var isPickingVideo: Bool
    @Binding var isPickingMovie: Bool
    @Binding var movie: PhotosPickerItem?
    @Binding var video: PickedVideo?
    @State private var isCopying = false

    func body(content: Content) -> some View {
        content
            .overlay { if isCopying { ProgressView("Getting the video…").padding(20).background(Theme.panel, in: RoundedRectangle(cornerRadius: 14)) } }
            .photosPicker(isPresented: $isPickingVideo, selection: $movie, matching: .videos)
            .onChange(of: movie) { _, item in
                guard let item else { return }
                isCopying = true
                Task {
                    do {
                        if let v = try await item.loadTransferable(type: PickedVideo.self) { video = PickedVideo(url: v.url, name: "Video") } else { model.show("That video couldn't be read.") }
                    } catch { model.show("That video couldn't be read: \(error.localizedDescription)") }
                    isCopying = false
                    movie = nil
                }
            }
            .background {
                Color.clear.fileImporter(isPresented: $isPickingMovie, allowedContentTypes: [.movie]) { result in
                    switch result {
                    case .success(let url):
                        let scoped = url.startAccessingSecurityScopedResource()
                        do { video = try PickedVideo.copy(url) } catch { model.show(error.localizedDescription) }
                        if scoped { url.stopAccessingSecurityScopedResource() }
                    case .failure(let error): model.show(error.localizedDescription)
                    }
                }
            }
    }
}

private extension LayersPanel {
    func carryButton(_ title: String, isMain: Bool) -> some View {
        Button { showsCarry = true } label: {
            Label(title, systemImage: "arrow.forward.to.line").fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 40)
                .foregroundStyle(isMain ? Theme.onAccent : Theme.text)
                .background(isMain ? Theme.accent : Theme.raised, in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(PressStyle())
        .accessibilityIdentifier("carryForward")
    }

    @ViewBuilder func maskControls(_ layer: AnimLayer) -> some View {
        Theme.line.frame(height: 1)
        if let mask = layer.mask {
            Toggle("Mask", isOn: Binding { mask.isOn } set: { v in model.editLayer(layer.id, "Mask") { $0.mask?.isOn = v } })
            Button { model.wantsMask.toggle() } label: {
                Text(model.isMasking ? "Painting on Mask" : "Paint on Mask").fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 36)
                    .foregroundStyle(model.isMasking ? Theme.onAccent : Theme.text)
                    .background(model.isMasking ? Theme.accent : Theme.raised, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(PressStyle())
            if model.isMasking {
                Text("Brushes hide this layer and the eraser brings it back. Red shows what's hidden.").foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Swap Hidden and Shown") { model.swapMask() }
                Spacer()
                Button("Delete Mask", role: .destructive) { model.editLayer(layer.id, "Delete Mask") { $0.mask = nil } }
            }
        } else {
            Button("Add Mask", systemImage: "theatermasks") { model.addMask() }
        }
    }
}

// MARK: Onion skin

struct OnionPanel: View {
    @Bindable var model: StudioModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle("Show onion skin", isOn: $model.onion.isOn)
            Group {
                LabeledSlider(title: "Opacity", value: $model.onion.opacity, range: 0.05...1)
                side("Previous drawings", $model.onion.showPrevious, $model.onion.previousCount, $model.onion.previousColor)
                side("Next drawings", $model.onion.showNext, $model.onion.nextCount, $model.onion.nextColor)
            }
            .disabled(!model.onion.isOn)
            .opacity(model.onion.isOn ? 1 : 0.4)
        }
        .font(.subheadline)
    }

    private func side(_ title: String, _ on: Binding<Bool>, _ count: Binding<Int>, _ color: Binding<RGBA>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Theme.line.frame(height: 1)
            Toggle(title, isOn: on)
            Stepper("Drawings shown: \(count.wrappedValue)", value: count, in: 1...8).monospacedDigit()
            ColorPicker("Tint", selection: Binding { Color(color.wrappedValue) } set: { color.wrappedValue = RGBA($0) }, supportsOpacity: false)
        }
    }
}

extension RGBA {
    init(_ color: Color) {
        let c = color.resolve(in: EnvironmentValues())
        func unit(_ x: Float) -> Double { Double(min(max(x, 0), 1)) }
        self.init(r: unit(c.red), g: unit(c.green), b: unit(c.blue))
    }
}

// MARK: Guides and input

struct GuidesPanel: View {
    @Bindable var model: StudioModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            LabeledContent("Symmetry") {
                Picker("Symmetry", selection: $model.symmetry) { ForEach(Symmetry.allCases) { Text($0.title).tag($0) } }
            }
            LabeledContent("Grid") {
                Picker("Grid", selection: $model.gridSpacing) {
                    Text("Off").tag(0.0)
                    ForEach([16.0, 32, 64, 128, 256], id: \.self) { Text("\(Int($0)) px").tag($0) }
                }
            }
            Theme.line.frame(height: 1)
            perspective
            Theme.line.frame(height: 1)
            Toggle("Even shapes", isOn: $model.evenShapes)
            Text("Draws perfect squares and circles, and snaps lines to 15° steps.").font(.caption).foregroundStyle(Theme.dim)
            Theme.line.frame(height: 1)
            Toggle("QuickShape", isOn: $model.quickShapes)
            Text("Hold still at the end of a stroke to turn it into a clean line, arc, circle, triangle or rectangle. Keep dragging to resize or turn it. Tap with another finger to make it perfectly even.")
                .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            Theme.line.frame(height: 1)
            LabeledSlider(title: "Fill tolerance", value: $model.fillTolerance, range: 0...0.9)
            Toggle("Fill looks at all layers", isOn: $model.fillUsesAllLayers)
            Theme.line.frame(height: 1)
            Toggle("Draw with a finger", isOn: $model.fingerDraws)
            Text("When off, one finger moves the canvas and only Apple Pencil or a pointer draws.").font(.caption).foregroundStyle(Theme.dim)
        }
        .font(.subheadline)
    }

    private func edit(_ name: String, _ change: @escaping (inout PerspectiveGuide) -> Void) {
        model.edit(name) { if var g = $0.perspective { change(&g); $0.perspective = g } }
    }

    @ViewBuilder private var perspective: some View {
        let guide = model.document.perspective
        LabeledContent("Perspective") {
            Picker("Perspective", selection: Binding { guide?.points.count ?? 0 } set: { n in
                let w = Double(model.document.width), h = Double(model.document.height)
                model.edit("Perspective Guide") { $0.perspective = n == 0 ? nil : .make(n, width: w, height: h) }
            }) {
                Text("Off").tag(0)
                Text("1 point").tag(1)
                Text("2 points").tag(2)
                Text("3 points").tag(3)
            }
            .accessibilityIdentifier("perspective")
        }
        if let guide {
            Toggle("Show lines", isOn: Binding { guide.isShown } set: { v in edit("Perspective Guide") { $0.isShown = v } })
            Toggle("Strokes follow lines", isOn: Binding { guide.snaps } set: { v in edit("Perspective Guide") { $0.snaps = v } }).disabled(!guide.isShown)
            Toggle("Move vanishing points", isOn: $model.movesGuides)
            LabeledSlider(title: "Lines", value: Binding { Double(guide.density) } set: { v in model.editLive { $0.perspective?.density = Int(v.rounded()) } }, range: 4...40, format: { "\(Int($0.rounded()))" }) {
                model.endLiveEdit("Perspective Guide")
            }
        }
    }
}
