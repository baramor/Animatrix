import SwiftUI

struct TimelinePanel: View {
    @Bindable var model: StudioModel
    @Bindable var workspace: Workspace
    @State private var dragStart: Double?
    @State private var showsInBetweens = false
    @State private var showsCarry = false

    var body: some View {
        VStack(spacing: 0) {
            Capsule().fill(Theme.raised).frame(width: 44, height: 5)
                .frame(maxWidth: .infinity).frame(height: 14)
                .contentShape(Rectangle())
                .gesture(DragGesture(coordinateSpace: .global)
                    .onChanged {
                        let start = dragStart ?? workspace.saved.timelineHeight
                        dragStart = start
                        workspace.saved.timelineHeight = min(520, max(130, start - $0.translation.height))
                    }
                    .onEnded { _ in dragStart = nil })
                .accessibilityLabel("Resize timeline")
            transport
            TimelineTracks(model: model, cell: workspace.saved.cellWidth)
        }
        .frame(height: workspace.saved.timelineHeight)
        .background(Theme.bar)
        .overlay(alignment: .top) { Theme.line.frame(height: 1) }
    }

    private var transport: some View {
        HStack(spacing: 2) {
            IconButton(title: "Previous drawing", symbol: "backward.end.fill", size: 38) { model.jump(-1) }.keyboardShortcut(.upArrow, modifiers: [])
            IconButton(title: "Back one frame", symbol: "chevron.left", size: 38) { model.step(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
            IconButton(title: model.isPlaying ? "Stop" : "Play", symbol: model.isPlaying ? "stop.fill" : "play.fill", isOn: model.isPlaying, size: 42) { model.togglePlayback() }
                .keyboardShortcut(.space, modifiers: [])
            IconButton(title: "Forward one frame", symbol: "chevron.right", size: 38) { model.step(1) }.keyboardShortcut(.rightArrow, modifiers: [])
            IconButton(title: "Next drawing", symbol: "forward.end.fill", size: 38) { model.jump(1) }.keyboardShortcut(.downArrow, modifiers: [])
            FrameCounter(model: model).padding(.horizontal, 10)
            IconButton(title: "Loop", symbol: "repeat", isOn: model.loops, size: 34) { model.loops.toggle() }
            playbackMenu
            Spacer(minLength: 8)
            if model.picksDrawings { PickBar(model: model).transition(.opacity.combined(with: .move(edge: .trailing))) } else { drawingButtons.transition(.opacity) }
            Image(systemName: "arrow.left.and.right").font(.caption).foregroundStyle(Theme.dim).padding(.leading, 8).accessibilityHidden(true)
            Slider(value: $workspace.saved.cellWidth, in: 6...60).frame(minWidth: 40, maxWidth: 84).accessibilityLabel("Timeline zoom")
        }
        .padding(.horizontal, 10)
        .frame(height: 46)
    }

    private var drawingButtons: some View {
        HStack(spacing: 2) {
            Button { model.addDrawing() } label: {
                Label("Drawing", systemImage: "plus").font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14).frame(height: 36)
                    .foregroundStyle(Theme.onAccent)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(PressStyle())
            .keyboardShortcut("n", modifiers: [])
            .accessibilityLabel("Add drawing")
            IconButton(title: "Duplicate drawing", symbol: "plus.square.on.square", size: 38) { model.duplicateDrawing() }.keyboardShortcut("d", modifiers: [])
            IconButton(title: "Hold one frame less", symbol: "minus", size: 38) { model.changeHold(by: -1) }.keyboardShortcut("-", modifiers: [])
            IconButton(title: "Hold one frame longer", symbol: "arrow.right.to.line", size: 38) { model.changeHold(by: 1) }.keyboardShortcut("=", modifiers: [])
            IconButton(title: "Delete drawing", symbol: "trash", size: 38) { model.deleteDrawing() }
            IconButton(title: "Select drawings", symbol: "checkmark.circle", size: 38) { model.startPicking() }
            drawingMenu
        }
    }

    private var playbackMenu: some View {
        Menu {
            Picker("Speed", selection: $model.speed) {
                ForEach([0.25, 0.5, 1, 2], id: \.self) { Text("\($0.formatted())× speed").tag($0) }
            }
            Section("Playback range") {
                Button("Start Here") { model.setRangeStart() }
                Button("End Here") { model.setRangeEnd() }
                Button("Play Whole Film") { model.clearRange() }.disabled(model.document.playbackRange == nil)
            }
        } label: { menuIcon("gauge.with.needle") }
        .accessibilityLabel("Playback options")
        .onChange(of: model.speed) { model.stop() }
    }

    private var drawingMenu: some View {
        Menu {
            Button("Copy Drawing", systemImage: "doc.on.doc") { model.copyDrawing() }.disabled(model.activeExposure == nil)
            Button("Select Drawings", systemImage: "checkmark.circle") { model.startPicking() }
            Button(model.copiedRun == nil ? "Paste as New Drawing" : "Paste Drawings", systemImage: "doc.on.clipboard") { model.pasteDrawing() }.disabled(!model.hasCopiedDrawing)
            Button("Make In-Betweens", systemImage: "wand.and.stars") { showsInBetweens = true }
            Button("Carry Details Forward", systemImage: "arrow.forward.to.line") { showsCarry = true }
            Button("Split Hold at Playhead", systemImage: "scissors") { model.splitHold() }
            Button("Delete and Leave Gap", systemImage: "rectangle.dashed") { model.deleteDrawing(leavingGap: true) }.disabled(model.activeExposure == nil)
            Menu("Retime Layer") {
                ForEach(1...4, id: \.self) { n in Button(["On Ones", "On Twos", "On Threes", "On Fours"][n - 1]) { model.retime(n) } }
            }
            Menu("Repeat Cycle") {
                ForEach([1, 2, 3, 5, 10], id: \.self) { n in Button(n == 1 ? "Once More" : "\(n) More Times") { model.repeatCycle(n) } }
            }
            Picker("New Drawings Hold For", selection: $model.newDrawingLength) {
                ForEach([1, 2, 3, 4, 6, 8, 12], id: \.self) { Text($0 == 1 ? "1 frame" : "\($0) frames").tag($0) }
            }
            .pickerStyle(.menu)
        } label: { menuIcon("ellipsis") }
        .accessibilityLabel("Drawing options")
        .fullScreenCover(isPresented: $showsInBetweens) { InBetweenView(model: model).preferredColorScheme(.dark) }
        .background { Color.clear.sheet(isPresented: $showsCarry) { CarryView(model: model) } }
    }

    private func menuIcon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.text).frame(width: 38, height: 38).contentShape(Rectangle())
    }
}

/// Separate so playback redraws only the numbers.
private struct FrameCounter: View {
    let model: StudioModel
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 3) {
                Text("\(model.currentFrame + 1)").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                Text("/ \(model.document.frameCount)").font(.footnote).foregroundStyle(Theme.dim)
            }
            if model.droppedFrames > 0 {
                Text("\(model.droppedFrames) skipped").font(.caption2).foregroundStyle(Theme.playhead)
            } else {
                Text(String(format: "%.2f s", Double(model.currentFrame) / Double(model.document.fps))).font(.caption2).foregroundStyle(Theme.dim)
            }
        }
        .monospacedDigit()
        .frame(minWidth: 72, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct ScrollOffsetKey: PreferenceKey {
    static let defaultValue = CGPoint.zero
    static func reduce(value: inout CGPoint, nextValue: () -> CGPoint) { value = nextValue() }
}

/// The ruler and layer names stay put by moving opposite to the scroll.
struct TimelineTracks: View {
    let model: StudioModel
    let cell: Double
    @State private var offset = CGPoint.zero

    static let names: CGFloat = 156, ruler: CGFloat = 36, row: CGFloat = 46, keys: CGFloat = 26

    /// Layers with movement get a second strip for their keys.
    static func height(_ layer: AnimLayer) -> CGFloat { height(layer.motion) }
    static func height(_ motion: Motion?) -> CGFloat { row + (motion?.isEmpty ?? true ? 0 : keys) }
    static func height(_ r: AnimDocument.Row) -> CGFloat { switch r { case .group(let g): height(g.motion); case .layer(let l): height(l) } }

    /// Where a swipe finds which drawings.
    struct Lane { var top: CGFloat, bottom: CGFloat; var layers: [UUID] }
    private func lanes(_ rows: [AnimDocument.Row], from top: CGFloat) -> [Lane] {
        var y = top
        return rows.map { r -> Lane in
            defer { y += Self.height(r) }
            switch r {
            // An open group's drawings are right below it.
            case .group(let g): return Lane(top: y, bottom: y + Self.row, layers: g.isOpen ? [] : model.document.members(of: g.id).map(\.id))
            case .layer(let l): return Lane(top: y, bottom: y + Self.row, layers: [l.id])
            }
        }
    }

    var body: some View {
        GeometryReader { space in
            let rows = model.document.rows
            let rigs = model.document.usedRigs
            let cameras = model.document.cameras
            let effects = model.document.animatedEffects
            // Room past the end to drop drawings and scrub.
            let frames = model.document.frameCount + 48
            let width = max(space.size.width, Self.names + CGFloat(frames) * cell)
            let above = Self.ruler + CGFloat(cameras.count + rigs.count + effects.count + model.document.audioTracks.count) * Self.row
            let height = max(space.size.height, above + rows.reduce(0) { $0 + Self.height($1) })
            let first = max(0, Int(offset.x / cell) - 2)
            let visible = first...(first + Int(space.size.width / cell) + 4)

            ScrollViewReader { scroller in
                ScrollView([.horizontal, .vertical]) {
                    ZStack(alignment: .topLeading) {
                        PlayheadAnchor(model: model, cell: cell, height: height)
                        VStack(spacing: 0) {
                            ForEach(cameras, id: \.id) { c in
                                KeyRow(model: model, target: .camera(c.id), motion: c.camera.motion, cell: cell, width: width - Self.names, height: Self.row,
                                       spans: cameras.count > 1 ? model.document.cameraSpans(c.id) : [])
                            }
                            ForEach(rigs) { rig in
                                KeyRow(model: model, target: .rig(rig.id), motion: rig.asMotion, cell: cell, width: width - Self.names, height: Self.row)
                            }
                            ForEach(effects, id: \.effect.id) { e in
                                KeyRow(model: model, target: .effect(e.owner, e.effect.id), motion: e.effect.asMotion, cell: cell, width: width - Self.names, height: Self.row)
                            }
                            // Sound sits on top, next to the mouth layer that follows it.
                            ForEach(model.document.audioTracks) { SoundRow(model: model, track: $0, cell: cell, visible: visible, width: width - Self.names) }
                            ForEach(rows) { r in
                                switch r {
                                case .group(let g): GroupRow(model: model, group: g, cell: cell, visible: visible, width: width - Self.names)
                                case .layer(let l): TrackRow(model: model, layer: l, cell: cell, visible: visible, width: width - Self.names)
                                }
                            }
                        }
                        .padding(.leading, Self.names).padding(.top, Self.ruler)
                        MarqueeBox(model: model)
                        Playhead(model: model, cell: cell, height: height - Self.ruler)
                            .offset(x: Self.names, y: Self.ruler)
                        Ruler(model: model, cell: cell, visible: visible, width: width - Self.names)
                            .offset(x: Self.names, y: offset.y)
                        VStack(spacing: 0) {
                            ForEach(cameras, id: \.id) { cameraName($0.id, $0.name, $0.camera) }
                            ForEach(rigs) { rigName($0) }
                            ForEach(effects, id: \.effect.id) { effectName($0.owner, $0.effect) }
                            ForEach(model.document.audioTracks) { soundName($0) }
                            ForEach(rows) { r in
                                switch r {
                                case .group(let g): groupName(g)
                                case .layer(let l): name(l)
                                }
                            }
                        }
                            .frame(width: Self.names)
                            .background(Theme.bar)
                            .overlay(alignment: .trailing) { Theme.line.frame(width: 1) }
                            .offset(x: offset.x, y: Self.ruler)
                        Theme.bar.frame(width: Self.names, height: Self.ruler).offset(x: offset.x, y: offset.y)
                    }
                    .frame(width: width, height: height, alignment: .topLeading)
                    .background(TimelineScrubber(model: model, cell: cell, lanes: lanes(rows, from: above)))
                    .background(GeometryReader { g in
                        let f = g.frame(in: .named("tracks"))
                        Color.clear.preference(key: ScrollOffsetKey.self, value: CGPoint(x: max(0, -f.minX), y: max(0, -f.minY)))
                    })
                }
                .coordinateSpace(name: "tracks")
                .onPreferenceChange(ScrollOffsetKey.self) { offset = $0 }
                .background(FollowPlayhead(model: model, scroller: scroller))
            }
        }
        .clipped()
    }

    private func effectName(_ owner: EffectOwner, _ effect: Effect) -> some View {
        var place = "Whole picture"
        if case .layer(let id) = owner, let i = model.document.index(of: id) { place = model.document.layers[i].name }
        if case .group(let id) = owner, let g = model.document.group(id) { place = g.name }
        return HStack(spacing: 7) {
            Image(systemName: effect.kind.symbol).font(.footnote).foregroundStyle(Theme.accent).frame(width: 18)
            VStack(alignment: .leading, spacing: 0) {
                Text(effect.kind.title).font(.footnote).lineLimit(1)
                Text(place).font(.caption2).foregroundStyle(Theme.dim).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 10).padding(.trailing, 4)
        .frame(width: Self.names, height: Self.row)
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
        .contentShape(Rectangle())
        .onTapGesture { model.activate(.effect(owner, effect.id)) }
        .contextMenu { Button("Delete All Effect Keys", systemImage: "trash", role: .destructive) { model.deleteAllKeys(of: .effect(owner, effect.id)) } }
    }

    private func rigName(_ rig: Rig) -> some View {
        let isActive = model.activeRig?.id == rig.id && model.tool.needsRig
        return HStack(spacing: 7) {
            Image(systemName: "figure.walk").font(.footnote).foregroundStyle(Theme.accent).frame(width: 18)
            Text(rig.name).font(.footnote.weight(isActive ? .semibold : .regular)).lineLimit(1)
            Spacer(minLength: 0)
            if rig.repeats { Image(systemName: "repeat").font(.caption2).foregroundStyle(Theme.dim).padding(.trailing, 6).accessibilityLabel("Repeats") }
        }
        .padding(.leading, 10).padding(.trailing, 4)
        .frame(width: Self.names, height: Self.row)
        .background(isActive ? Theme.accent.opacity(0.18) : .clear)
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
        .contentShape(Rectangle())
        .onTapGesture { model.activate(.rig(rig.id)) }
        .contextMenu {
            Button("Delete All Poses", systemImage: "trash", role: .destructive) { model.deleteAllKeys(of: .rig(rig.id)) }.disabled(rig.keys.isEmpty)
        }
    }

    private func soundName(_ track: AudioTrack) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "waveform").font(.footnote).foregroundStyle(Theme.dim).frame(width: 18)
            Text(track.name).font(.footnote).lineLimit(1)
            Spacer(minLength: 0)
            IconButton(title: track.isMuted ? "Unmute \(track.name)" : "Mute \(track.name)", symbol: track.isMuted ? "speaker.slash" : "speaker.wave.2", size: 30) {
                model.editAudio("Mute Track") { tracks in for i in tracks.indices where tracks[i].id == track.id { tracks[i].isMuted.toggle() } }
            }
        }
        .padding(.leading, 10).padding(.trailing, 4)
        .frame(width: Self.names, height: Self.row)
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
        .contentShape(Rectangle())
        .onTapGesture { model.selectedClipID = track.clips.first?.id }
        .contextMenu { Button("Delete Sound", systemImage: "trash", role: .destructive) { model.deleteTrack(track.id) } }
    }

    private func cameraName(_ id: UUID?, _ name: String, _ camera: Camera) -> some View {
        let isActive = model.editsCamera && model.chosenCamera == id
        let isLive = model.document.liveCamera(at: model.currentFrame) == id
        return HStack(spacing: 7) {
            Image(systemName: isLive ? "video.fill" : "video").font(.footnote).foregroundStyle(isLive ? Theme.accent : Theme.dim).frame(width: 18)
            Text(name).font(.footnote.weight(isActive ? .semibold : .regular)).lineLimit(1)
            Spacer(minLength: 0)
            if id == nil {
                IconButton(title: model.looksThroughCamera ? "Leave camera view" : "Look through camera", symbol: "viewfinder", isOn: model.looksThroughCamera, size: 30) {
                    model.looksThroughCamera.toggle()
                }
            } else {
                IconButton(title: "Switch to \(name) here", symbol: "arrow.triangle.branch", isOn: isLive, size: 30) { if !isLive { model.switchCamera(to: id) } }
            }
        }
        .padding(.leading, 10).padding(.trailing, 4)
        .frame(width: Self.names, height: Self.row)
        .background(isActive ? Theme.accent.opacity(0.18) : .clear)
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
        .contentShape(Rectangle())
        .onTapGesture { model.activate(.camera(id)) }
        .contextMenu {
            if !isLive { Button("Switch to \(name) Here", systemImage: "arrow.triangle.branch") { model.switchCamera(to: id) } }
            Button("Delete All Camera Keys", systemImage: "diamond", role: .destructive) { model.deleteAllKeys(of: .camera(id)) }.disabled(camera.motion.isEmpty)
            Button("Remove Camera", systemImage: "trash", role: .destructive) { model.removeCamera(id) }
        }
    }

    private func groupName(_ g: LayerGroup) -> some View {
        let isActive = g.id == model.activeGroupID && !model.editsCamera
        return HStack(spacing: 4) {
            Button { model.toggleOpen(g.id) } label: {
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.dim)
                    .rotationEffect(.degrees(g.isOpen ? 90 : 0)).frame(width: 26, height: 40).contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel(g.isOpen ? "Close \(g.name)" : "Open \(g.name)")
            Image(systemName: g.isOpen ? "folder" : "folder.fill").font(.footnote).foregroundStyle(g.label == 0 ? Theme.accent : Theme.labels[min(g.label, Theme.labels.count - 1)])
            Text(g.name).font(.footnote.weight(.semibold)).lineLimit(1)
            Spacer(minLength: 0)
            if g.isLocked { Image(systemName: "lock.fill").font(.caption2).foregroundStyle(Theme.dim) }
            IconButton(title: g.isVisible ? "Hide \(g.name)" : "Show \(g.name)", symbol: g.isVisible ? "eye" : "eye.slash", size: 30) {
                model.editGroup(g.id, "Show or Hide Group") { $0.isVisible.toggle() }
            }
        }
        .padding(.leading, 2).padding(.trailing, 4)
        .frame(width: Self.names, height: Self.height(g.motion))
        .background(isActive ? Theme.accent.opacity(0.18) : Color.white.opacity(0.04))
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
        .contentShape(Rectangle())
        .onTapGesture { model.activate(MotionTarget.group(g.id)) }
        .contextMenu {
            Button("Select Its Drawings", systemImage: "checkmark.circle") { model.startPicking(); model.pickAll(in: model.document.members(of: g.id)) }
            Button("Duplicate Group", systemImage: "plus.square.on.square") { model.duplicateGroup(g.id) }
            Button("Ungroup", systemImage: "folder.badge.minus") { model.ungroup(g.id) }
            if !(g.motion?.isEmpty ?? true) { Button("Delete All Movement Keys", systemImage: "diamond", role: .destructive) { model.deleteAllKeys(of: .group(g.id)) } }
            Button("Delete Group and Layers", systemImage: "trash", role: .destructive) { model.deleteGroup(g.id) }
        }
    }

    private func name(_ layer: AnimLayer) -> some View {
        let isActive = layer.id == model.activeLayerID && !model.editsCamera && model.activeGroupID == nil
        return HStack(spacing: 7) {
            RoundedRectangle(cornerRadius: 2).fill(Theme.labels[min(layer.label, Theme.labels.count - 1)]).frame(width: 4, height: 24)
            Text(layer.name).font(.footnote.weight(isActive ? .semibold : .regular)).lineLimit(1)
            Spacer(minLength: 0)
            if layer.isVector { Image(systemName: "square.on.circle").font(.caption2).foregroundStyle(Theme.dim).accessibilityLabel("Vector layer") }
            if layer.isLocked { Image(systemName: "lock.fill").font(.caption2).foregroundStyle(Theme.dim) }
            IconButton(title: layer.isVisible ? "Hide \(layer.name)" : "Show \(layer.name)", symbol: layer.isVisible ? "eye" : "eye.slash", size: 30) {
                model.editLayer(layer.id, "Show or Hide Layer") { $0.isVisible.toggle() }
            }
        }
        .padding(.leading, layer.group == nil ? 10 : 24).padding(.trailing, 4)
        .frame(width: Self.names, height: Self.height(layer))
        .background(isActive ? Theme.accent.opacity(0.18) : .clear)
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
        .contentShape(Rectangle())
        .onTapGesture { model.activate(MotionTarget.layer(layer.id)) }
        .contextMenu {
            Button("Select Its Drawings", systemImage: "checkmark.circle") { model.startPicking(); model.pickAll(in: [layer]) }
            GroupMenu(model: model, layer: layer)
            Button("Duplicate Layer", systemImage: "plus.square.on.square") { model.duplicateLayer(layer.id) }
            if !(layer.motion?.isEmpty ?? true) {
                Button("Delete All Movement Keys", systemImage: "diamond", role: .destructive) { model.deleteAllKeys(of: .layer(layer.id)) }
            }
            Button("Delete Layer", systemImage: "trash", role: .destructive) { model.deleteLayer(layer.id) }
        }
    }
}

/// Invisible marker the scroll view can bring into view. It is wide enough that
/// the playhead never ends up hidden behind the layer names.
private struct PlayheadAnchor: View {
    let model: StudioModel
    let cell: Double
    let height: CGFloat
    var body: some View {
        Color.clear.frame(width: TimelineTracks.names + cell * 2, height: 1).id("playhead")
            .padding(.leading, CGFloat(model.currentFrame) * cell)
            .allowsHitTesting(false)
    }
}

private struct FollowPlayhead: View {
    let model: StudioModel
    let scroller: ScrollViewProxy
    var body: some View {
        Color.clear.onChange(of: model.currentFrame) { if !model.isPlaying && !model.isScrubbing { scroller.scrollTo("playhead") } }
    }
}

private struct Playhead: View {
    let model: StudioModel
    let cell: Double
    let height: CGFloat
    var body: some View {
        Theme.playhead.opacity(0.14)
            .overlay(alignment: .leading) { Theme.playhead.frame(width: 1.5) }
            .frame(width: cell, height: height)
            .offset(x: CGFloat(model.currentFrame) * cell)
            .allowsHitTesting(false)
    }
}

private struct Ruler: View {
    let model: StudioModel
    let cell: Double
    let visible: ClosedRange<Int>
    let width: CGFloat

    /// Labels at least 34 points apart, on round numbers.
    private var labelEvery: Int { [1, 2, 5, 10, 25, 50, 100].first { Double($0) * cell >= 34 } ?? 100 }

    var body: some View {
        let range = model.document.activeRange
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Theme.panel))
            context.fill(Path(CGRect(x: Double(range.first) * cell, y: size.height - 4, width: Double(range.count) * cell, height: 4)), with: .color(Theme.accent.opacity(0.75)))
            for frame in visible {
                let x = Double(frame) * cell
                let second = frame % model.document.fps == 0
                let labelled = frame == 0 || (frame + 1) % labelEvery == 0
                if second || labelled || cell >= 12 {
                    context.fill(Path(CGRect(x: x, y: second ? 0 : size.height - 10, width: 1, height: size.height)), with: .color(.white.opacity(second ? 0.28 : 0.13)))
                }
                if labelled {
                    context.draw(Text("\(frame + 1)").font(.system(size: 10)).monospacedDigit().foregroundStyle(Theme.dim), at: CGPoint(x: x + 4, y: 13), anchor: .leading)
                }
            }
        }
        .frame(width: width, height: TimelineTracks.ruler)
        .overlay(alignment: .topLeading) { RulerKnob(model: model, cell: cell) }
        .contentShape(Rectangle())
        // Dragging is handled by TimelineScrubber, here and on the tracks below.
        .onTapGesture { p in
            model.stop()
            model.scrub(to: Int((p.x / cell).rounded(.down)))
        }
        .accessibilityElement()
        .accessibilityLabel("Playhead, frame \(model.currentFrame + 1)")
        .accessibilityAdjustableAction { model.step($0 == .increment ? 1 : -1) }
    }
}

private struct RulerKnob: View {
    let model: StudioModel
    let cell: Double
    var body: some View {
        Text(verbatim: "\(model.currentFrame + 1)").font(.system(size: 12, weight: .bold)).monospacedDigit().foregroundStyle(.white)
            .fixedSize()
            .frame(width: max(32, cell), height: 24)
            .background(Theme.playhead, in: RoundedRectangle(cornerRadius: 6))
            .offset(x: CGFloat(model.currentFrame) * cell + (cell - max(32, cell)) / 2, y: 4)
            .allowsHitTesting(false)
    }
}

private struct TrackRow: View {
    let model: StudioModel
    let layer: AnimLayer
    let cell: Double
    let visible: ClosedRange<Int>
    let width: CGFloat

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.white.opacity(0.015)
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { tap in
                    model.stop()
                    model.activate(MotionTarget.layer(layer.id))
                    model.go(to: Int(tap.location.x / cell))
                })
            // One being carried has to stay, or its touch would end with it.
            ForEach(layer.exposures.filter { ($0.end >= visible.lowerBound && $0.start <= visible.upperBound) || model.carriedFrom[$0.id] != nil }) { e in
                ExposureBlock(model: model, layer: layer, exposure: e, cell: cell)
            }
        }
        .frame(width: width, height: TimelineTracks.row, alignment: .topLeading)
        .overlay(alignment: .topLeading) {
            if let motion = layer.motion, !motion.isEmpty {
                KeyRow(model: model, target: .layer(layer.id), motion: motion, cell: cell, width: width, height: TimelineTracks.keys)
                    .offset(y: TimelineTracks.row)
            }
        }
        .frame(height: TimelineTracks.height(layer), alignment: .top)
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
        .opacity(model.document.isShown(layer) ? 1 : 0.4)
    }
}

/// Diamonds for movement keys. Tap one to go to it, drag it to retime.
private struct KeyRow: View {
    let model: StudioModel
    let target: MotionTarget
    let motion: Motion
    let cell: Double
    let width: CGFloat
    let height: CGFloat
    /// Where a camera is the one the film sees through.
    var spans: [FrameRange] = []
    @State private var shift = 0.0
    @State private var isLifted = false
    @State private var showsMenu = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(spans, id: \.first) { s in
                RoundedRectangle(cornerRadius: 5).fill(Theme.accent.opacity(0.24)).padding(.vertical, 4)
                    .frame(width: CGFloat(s.count) * cell, height: height).offset(x: CGFloat(s.first) * cell).allowsHitTesting(false)
            }
            Theme.accent.opacity(isLifted ? 0.16 : 0.05)
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { tap in
                    model.stop()
                    model.activate(target)
                    model.go(to: Int(tap.location.x / cell))
                })
                .modifier(HoldToMove(model: model, cell: cell, isLocked: true, shift: $shift, isLifted: $isLifted, move: { _ in }, menu: { showsMenu = !motion.isEmpty }))
            if let first = motion.keys.first?.frame, let last = motion.keys.last?.frame, last > first {
                Theme.accent.opacity(0.5).frame(width: CGFloat(last - first) * cell, height: 2)
                    .offset(x: (CGFloat(first) + 0.5) * cell, y: height / 2 - 1)
                    .allowsHitTesting(false)
            }
            ForEach(motion.keys) { KeyMark(model: model, target: target, key: $0, cell: cell, height: height) }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
        .alert("Delete All \(motion.keys.count) Keys?", isPresented: $showsMenu) {
            Button("Cancel", role: .cancel) {}
            Button("Delete All Keys", role: .destructive) { model.deleteAllKeys(of: target) }
        }
    }
}

private struct KeyMark: View {
    let model: StudioModel
    let target: MotionTarget
    let key: Keyframe
    let cell: Double
    let height: CGFloat
    @State private var shift = 0.0
    @State private var isLifted = false
    @State private var showsMenu = false

    var body: some View {
        let size: CGFloat = isLifted ? 19 : 13
        let isCurrent = key.frame == model.currentFrame
        RoundedRectangle(cornerRadius: 2).fill(isCurrent ? Color.white : Theme.accent)
            .frame(width: size, height: size)
            .rotationEffect(.degrees(45))
            .frame(width: 30, height: height)
            .contentShape(Rectangle())
            .offset(x: (CGFloat(key.frame) + 0.5) * cell - 15 + (shift / cell).rounded() * cell)
            .onTapGesture {
                model.stop()
                model.activate(target)
                model.go(to: key.frame)
            }
            .modifier(HoldToMove(model: model, cell: cell, shift: $shift, isLifted: $isLifted, move: { by in
                model.editMotion("Move Key", of: target) { $0.move(key.id, to: max(0, key.frame + by)) }
            }, menu: { showsMenu = true }))
            .confirmationDialog("Key at Frame \(key.frame + 1)", isPresented: $showsMenu, titleVisibility: .visible) {
                Button("Delete Key", role: .destructive) { model.editMotion("Delete Key", of: target) { $0.remove(key.id) } }
                Button("Delete All Keys", role: .destructive) { model.deleteAllKeys(of: target) }
            }
            .accessibilityElement()
            .accessibilityLabel("Key at frame \(key.frame + 1), \(key.ease.name)")
            .accessibilityAddTraits(.isButton)
    }
}

/// A group's own strip: what its layers hold, in short, and the keys that move them all.
private struct GroupRow: View {
    let model: StudioModel
    let group: LayerGroup
    let cell: Double
    let visible: ClosedRange<Int>
    let width: CGFloat

    var body: some View {
        let layers = Array(model.document.members(of: group.id).reversed())
        let isPicked = { (e: Exposure) in model.pickedDrawings.contains(e.id) }
        ZStack(alignment: .topLeading) {
            Color.white.opacity(0.045)
            Canvas { context, size in
                let lane = min(8, (size.height - 14) / Double(max(1, layers.count)))
                let top = (size.height - lane * Double(layers.count)) / 2
                for (i, l) in layers.enumerated() {
                    let color = Theme.labels[min(l.label, Theme.labels.count - 1)]
                    for e in l.exposures where e.end >= visible.lowerBound && e.start <= visible.upperBound {
                        let bar = CGRect(x: Double(e.start) * cell + 1, y: top + lane * Double(i) + 0.75, width: max(2, Double(e.length) * cell - 2), height: max(1.5, lane - 1.5))
                        context.fill(Path(roundedRect: bar, cornerRadius: min(2.5, bar.height / 2)), with: .color(isPicked(e) ? Theme.accent : color.opacity(model.document.isShown(l) ? 0.8 : 0.3)))
                    }
                }
            }
            .allowsHitTesting(false)
        }
        .frame(width: width, height: TimelineTracks.row)
        .contentShape(Rectangle())
        .gesture(SpatialTapGesture().onEnded { tap in
            model.stop()
            if model.picksDrawings { model.pickAll(in: layers); return }
            model.activate(MotionTarget.group(group.id))
            model.go(to: Int(tap.location.x / cell))
        })
        .accessibilityElement()
        .accessibilityLabel("Drawings in \(group.name)")
        .overlay(alignment: .topLeading) {
            if let motion = group.motion, !motion.isEmpty {
                KeyRow(model: model, target: .group(group.id), motion: motion, cell: cell, width: width, height: TimelineTracks.keys).offset(y: TimelineTracks.row)
            }
        }
        .frame(height: TimelineTracks.height(group.motion), alignment: .top)
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
        .opacity(group.isVisible ? 1 : 0.4)
    }
}

/// Where a drawing sits. One being carried stays right under the finger; the others slide.
private struct Place: ViewModifier {
    let model: StudioModel
    let x: CGFloat
    let from: CGFloat?
    func body(content: Content) -> some View {
        content.offset(x: from.map { $0 + model.carriedBy } ?? x).transaction { if from != nil { $0.animation = nil } }
    }
}

private struct MarqueeBox: View {
    let model: StudioModel
    var body: some View {
        if let b = model.marquee {
            RoundedRectangle(cornerRadius: 4).fill(Theme.accent.opacity(0.16))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.accent, lineWidth: 1.5))
                .frame(width: b.width, height: b.height).offset(x: b.minX, y: b.minY).allowsHitTesting(false)
        }
    }
}

/// What can be done with the picked drawings, in place of the single-drawing buttons.
private struct PickBar: View {
    let model: StudioModel

    var body: some View {
        let count = model.pickedCount
        HStack(spacing: 2) {
            Text(count == 0 ? "Tap or swipe drawings" : (count == 1 ? "1 drawing" : "\(count) drawings"))
                .font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(1).contentTransition(.numericText()).padding(.trailing, 6)
                .accessibilityIdentifier("pickedCount")
            Group {
                Menu {
                    Section("Play them again after themselves") {
                        ForEach([1, 2, 3, 5, 10, 20], id: \.self) { n in Button(n == 1 ? "Once More" : "\(n) More Times") { model.repeatPicked(n) } }
                    }
                } label: { icon("repeat") }
                .accessibilityLabel("Repeat cycle")
                IconButton(title: "Duplicate drawings", symbol: "plus.square.on.square", size: 38) { model.duplicatePicked() }
                IconButton(title: "Copy drawings", symbol: "doc.on.doc", size: 38) { model.copyPicked() }
                IconButton(title: "Hold each one frame less", symbol: "minus", size: 38) { model.holdPicked(by: -1) }
                IconButton(title: "Hold each one frame longer", symbol: "arrow.right.to.line", size: 38) { model.holdPicked(by: 1) }
                IconButton(title: "Delete drawings", symbol: "trash", size: 38) { model.deletePicked() }.keyboardShortcut(.delete, modifiers: [])
            }
            .disabled(count == 0)
            .opacity(count == 0 ? 0.35 : 1)
            Menu {
                Section("Select") {
                    Button("Everything on This Layer", systemImage: "square.stack") { model.activeLayer.map { model.pickAll(in: [$0]) } }
                    if let g = model.activeLayer?.group { Button("Everything in This Group", systemImage: "folder") { model.pickAll(in: model.document.members(of: g)) } }
                    Button("This Layer From Here On", systemImage: "arrow.right.to.line") { model.activeLayer.map { model.pickAll(in: [$0], fromPlayhead: true) } }
                    Button("All Layers From Here On", systemImage: "arrow.right.to.line.compact") { model.pickAll(in: model.document.layers, fromPlayhead: true) }
                    Button("Nothing", systemImage: "circle") { model.pickedDrawings = [] }.disabled(count == 0)
                }
                Section {
                    Menu("Retime") { ForEach(1...4, id: \.self) { n in Button(["On Ones", "On Twos", "On Threes", "On Fours"][n - 1]) { model.retimePicked(n) } } }.disabled(count == 0)
                    Button("Reverse Order", systemImage: "arrow.uturn.backward") { model.reversePicked() }.disabled(count < 2)
                    Button("Paste Drawings", systemImage: "doc.on.clipboard") { model.pasteRun() }.disabled(!model.hasCopiedDrawing || model.copiedRun == nil)
                    Button("Delete and Leave Gap", systemImage: "rectangle.dashed", role: .destructive) { model.deletePicked(leavingGap: true) }.disabled(count == 0)
                }
            } label: { icon("ellipsis") }
            .accessibilityLabel("Selection options")
            Button { model.smoothly { model.picksDrawings = false } } label: {
                Text("Done").font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(height: 36)
                    .foregroundStyle(Theme.onAccent).background(Theme.accent, in: RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Done selecting")
        }
    }

    private func icon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.text).frame(width: 38, height: 38).contentShape(Rectangle())
    }
}

/// One drawing. Tap to go to it, press and drag to move it, drag either end to change how long it holds.
private struct ExposureBlock: View {
    let model: StudioModel
    let layer: AnimLayer
    let exposure: Exposure
    let cell: Double
    /// The end being dragged: true for the start.
    @State private var held: Bool?
    @State private var showsMenu = false

    var body: some View {
        let from = model.carriedFrom[exposure.id], isLifted = from != nil
        let isPicked = model.pickedDrawings.contains(exposure.id), canPick = model.document.canPick(layer)
        let isActive = !model.picksDrawings && layer.id == model.activeLayerID && exposure.contains(model.currentFrame)
        let length = exposure.length, hasHandles = (isActive || held != nil) && canPick && !isLifted && !model.picksDrawings
        let shape = RoundedRectangle(cornerRadius: min(6, cell / 4))
        shape.fill(Color(white: 0.86))
            .overlay(alignment: .leading) {
                if let image = model.thumbnails[exposure.drawing], cell * Double(length) > 14 {
                    Image(uiImage: image).resizable().scaledToFit().padding(2)
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(isActive ? Theme.accent : Theme.labels[min(layer.label, Theme.labels.count - 1)], lineWidth: isActive ? 2.5 : 1.5))
            .overlay(alignment: .bottomLeading) {
                if let m = layer.mouth(of: exposure), cell * Double(length) > 13 {
                    Text(m.letter).font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                        .frame(minWidth: 13, minHeight: 13).background(Theme.raised, in: RoundedRectangle(cornerRadius: 3)).padding(2)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if exposure.morph != nil && cell * Double(length) > 24 {
                    Image(systemName: "arrow.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.onAccent)
                        .frame(width: 16, height: 14).background(Theme.accent, in: RoundedRectangle(cornerRadius: 3)).padding(3).padding(.trailing, isActive ? 6 : 0)
                }
            }
            .frame(width: max(3, CGFloat(length) * cell - 2), height: TimelineTracks.row - 8)
            .padding(.vertical, 4).padding(.horizontal, 1)
            .overlay {
                if isPicked {
                    shape.fill(Theme.accent.opacity(0.38)).overlay(shape.strokeBorder(Theme.accent, lineWidth: 3)).padding(.vertical, 4).padding(.horizontal, 1)
                        .overlay(alignment: .topTrailing) {
                            if cell * Double(length) > 20 {
                                Image(systemName: "checkmark.circle.fill").font(.system(size: 14, weight: .bold)).symbolRenderingMode(.palette).foregroundStyle(Theme.onAccent, Theme.accent).padding(.top, 7).padding(.trailing, 4)
                            }
                        }
                        .transition(.opacity)
                }
            }
            .animation(.snappy(duration: 0.15), value: isPicked)
            .opacity(model.picksDrawings && !canPick ? 0.45 : 1)
            .contentShape(Rectangle())
            .scaleEffect(isLifted ? 1.06 : 1)
            .shadow(color: .black.opacity(isLifted ? 0.5 : 0), radius: 8, y: 4)
            .animation(.snappy(duration: 0.15), value: isLifted)
            .gesture(SpatialTapGesture().onEnded { tap in
                model.stop()
                if model.picksDrawings { model.togglePick(exposure.id, in: layer); return }
                model.activate(MotionTarget.layer(layer.id))
                model.go(to: exposure.start + min(exposure.length - 1, max(0, Int(tap.location.x / cell))))
            })
            .modifier(HoldToCarry(model: model, hold: isPicked ? 0.12 : 0.3, carried: { model.carried(with: exposure.id, in: layer) }, menu: { showsMenu = true }))
            .confirmationDialog("Drawing at Frame \(exposure.start + 1)", isPresented: $showsMenu, titleVisibility: .visible) {
                if canPick { Button(isPicked ? "Deselect" : "Select") { if model.picksDrawings { model.togglePick(exposure.id, in: layer) } else { model.startPicking([exposure.id]) } } }
                Button("Duplicate") {
                    model.activate(MotionTarget.layer(layer.id))
                    model.go(to: exposure.start)
                    model.duplicateDrawing()
                }
                Button("Delete", role: .destructive) { model.deleteExposure(exposure.id, in: layer.id) }
                Button("Delete and Leave Gap", role: .destructive) { model.deleteExposure(exposure.id, in: layer.id, leavingGap: true) }
            }
            .accessibilityElement()
            .accessibilityLabel((layer.mouth(of: exposure).map { "\($0.title) mouth" } ?? "Drawing") + " at frame \(exposure.start + 1), held for \(exposure.length)")
            .accessibilityAddTraits(isActive || isPicked ? [.isButton, .isSelected] : .isButton)
            // On top of everything above, so touching it can't tap, lift or move the drawing.
            .overlay(alignment: .trailing) { if hasHandles { handle(isStart: false) } }
            .overlay(alignment: .leading) { if hasHandles { handle(isStart: true) } }
            .modifier(Place(model: model, x: CGFloat(exposure.start) * cell, from: from.map { CGFloat($0) * cell }))
            .zIndex(isLifted || held != nil ? 2 : (isActive ? 1 : 0))
    }

    /// One end to drag. A quick drag takes the drawings attached to it along; resting first leaves them alone.
    private func handle(isStart: Bool) -> some View {
        let width = CGFloat(exposure.length) * cell
        let beside = isStart ? layer.exposures.last { $0.end <= exposure.start } : layer.exposures.first { $0.start >= exposure.end }
        let gap: CGFloat = isStart ? CGFloat(exposure.start - (beside?.end ?? 0)) * cell : beside.map { CGFloat($0.start - exposure.end) * cell } ?? .infinity
        // A neighbor right beside it keeps half of itself to tap.
        let room = gap + (beside.map { min(12, CGFloat($0.length) * cell * 0.5) } ?? 0)
        let frames = { (points: Double) in Int((points / cell).rounded()) }
        return EdgeHandle(model: model, inside: min(12, width * 0.35), outside: min(24, room), isStart: isStart,
                          label: (isStart ? "Start of drawing at frame " : "Length of drawing at frame ") + "\(exposure.start + 1)", canPin: true,
                          drag: { by, keeps in
            guard let by else { model.cancelEdge(); held = nil; return }
            held = isStart
            model.dragEdge(exposure.id, in: layer.id, isStart: isStart, by: frames(by), keepsOthers: keeps)
        }, done: { by, keeps in
            model.dragEdge(exposure.id, in: layer.id, isStart: isStart, by: frames(by), keepsOthers: keeps)
            model.endEdge(exposure.id, isStart: isStart, wanted: frames(by), keepsOthers: keeps)
        }, menu: { showsMenu = true })
    }
}
