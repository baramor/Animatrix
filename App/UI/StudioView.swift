import SwiftUI

enum PanelKind: String, CaseIterable, Codable, Identifiable {
    case color, brush, layers, shape, motion, rig, sound, effects, onion, guides
    var id: String { rawValue }
    var title: String {
        switch self {
        case .color: return "Color"
        case .brush: return "Brushes"
        case .layers: return "Layers"
        case .motion: return "Motion"
        case .shape: return "Shape"
        case .rig: return "Rig"
        case .sound: return "Sound"
        case .effects: return "Effects"
        case .onion: return "Onion Skin"
        case .guides: return "Guides and Input"
        }
    }
    var symbol: String {
        switch self {
        case .color: return "paintpalette"
        case .brush: return "slider.horizontal.3"
        case .layers: return "square.3.layers.3d"
        case .motion: return "point.topleft.down.to.point.bottomright.curvepath"
        case .shape: return "square.on.circle"
        case .rig: return "figure.walk"
        case .sound: return "waveform"
        case .effects: return "sparkles"
        case .onion: return "circle.dotted.circle"
        case .guides: return "grid"
        }
    }
}

/// Which panels are open and where they were left.
@MainActor
@Observable
final class Workspace {
    struct Saved: Codable {
        var open: [PanelKind] = [.layers]
        var offsets: [String: CGSize] = [:]
        var timelineHeight = 230.0
        var cellWidth = 22.0
    }
    var saved: Saved { didSet { Settings.save(saved, "workspace") } }
    var isFullScreen = false

    init() { saved = Settings.load("workspace") ?? Saved() }

    func isOpen(_ p: PanelKind) -> Bool { saved.open.contains(p) }
    func toggle(_ p: PanelKind) {
        if let i = saved.open.firstIndex(of: p) { saved.open.remove(at: i) } else { saved.open.append(p) }
    }
    func bringForward(_ p: PanelKind) {
        guard saved.open.last != p, let i = saved.open.firstIndex(of: p) else { return }
        saved.open.append(saved.open.remove(at: i))
    }
}

struct StudioView: View {
    @Bindable var model: StudioModel
    let film: FilmModel
    let close: () -> Void
    @State private var workspace = Workspace()
    @State private var showsExport = false
    @State private var showsFilm = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(spacing: 0) {
            if !workspace.isFullScreen { topBar }
            GeometryReader { space in
                HStack(spacing: 0) {
                    if !workspace.isFullScreen { ToolRail(model: model, workspace: workspace, isShort: space.size.height < 730) }
                    stage
                }
            }
            if !workspace.isFullScreen { TimelinePanel(model: model, workspace: workspace) }
        }
        .background(Theme.backdrop)
        .overlay { BusyCover(model: model).animation(.easeOut(duration: 0.15), value: model.busy != nil) }
        .foregroundStyle(Theme.text)
        .tint(Theme.accent)
        .ignoresSafeArea(.keyboard)
        .statusBarHidden(workspace.isFullScreen)
        .persistentSystemOverlays(workspace.isFullScreen ? .hidden : .automatic)
        .sheet(isPresented: $showsExport) { ExportView(model: model, film: film) }
        .sheet(isPresented: $showsFilm) { FilmSettingsView(model: model, film: film) }
        .onChange(of: phase) { _, new in
            guard new != .active else { return }
            film.settle()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in model.renderer.trimCache() }
    }

    private var stage: some View {
        GeometryReader { space in
            ZStack(alignment: .topTrailing) {
                CanvasView(model: model)
                if !workspace.isFullScreen {
                    ForEach(workspace.saved.open) { kind in
                        FloatingPanel(kind: kind, workspace: workspace, space: space.size) { content(of: kind) }
                    }
                }
            }
            .overlay(alignment: .bottom) { VStack(spacing: 8) { RigBar(model: model); SimplifyBar(model: model); FillBar(model: model); VectorBar(model: model); SelectionBar(model: model) }.padding(.bottom, 16) }
            .overlay(alignment: .top) { TextCard(model: model) }
            .overlay(alignment: .top) { notice }
            .background { CopyKeys(model: model) }
            .overlay(alignment: .topLeading) { cameraBadge }
            .overlay(alignment: .topLeading) { modeBadge }
            .overlay(alignment: .bottomLeading) { if workspace.isFullScreen { fullScreenControls } }
        }
        .clipped()
    }

    @ViewBuilder private func content(of kind: PanelKind) -> some View {
        switch kind {
        case .color: ColorPanel(model: model)
        case .brush: BrushPanel(model: model)
        case .layers: LayersPanel(model: model)
        case .motion: MotionPanel(model: model)
        case .shape: ShapePanel(model: model)
        case .rig: RigPanel(model: model)
        case .sound: SoundPanel(model: model)
        case .effects: EffectsPanel(model: model)
        case .onion: OnionPanel(model: model)
        case .guides: GuidesPanel(model: model)
        }
    }

    @ViewBuilder private var notice: some View {
        ZStack {
            if let text = model.notice {
                Text(text)
                    .font(.callout)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Theme.raised, in: Capsule())
                    .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
                    .padding(.top, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .animation(.snappy(duration: 0.25), value: model.notice)
    }

    @ViewBuilder private var cameraBadge: some View {
        if model.looksThroughCamera && !workspace.isFullScreen {
            Button { model.looksThroughCamera = false } label: {
                Label("Leave camera view", systemImage: "video.fill").font(.footnote.weight(.semibold))
                    .padding(.horizontal, 14).frame(height: 40)
                    .foregroundStyle(Theme.onAccent).background(Theme.accent, in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(PressStyle()).padding(14)
        }
    }

    /// Says where strokes are going when it isn't the artwork.
    @ViewBuilder private var modeBadge: some View {
        if !workspace.isFullScreen, !model.looksThroughCamera, model.isMasking || model.movesGuides {
            Button { if model.movesGuides { model.movesGuides = false } else { model.wantsMask = false } } label: {
                Label(model.movesGuides ? "Done moving points" : "Leave mask", systemImage: model.movesGuides ? "perspective" : "theatermasks.fill").font(.footnote.weight(.semibold))
                    .padding(.horizontal, 14).frame(height: 40)
                    .foregroundStyle(Theme.onAccent).background(Theme.accent, in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(PressStyle()).padding(14)
        }
    }

    private var fullScreenControls: some View {
        HStack(spacing: 2) {
            IconButton(title: "Leave full screen", symbol: "arrow.down.right.and.arrow.up.left") { workspace.isFullScreen = false }
                .keyboardShortcut("f", modifiers: [.command, .shift])
            IconButton(title: "Undo", symbol: "arrow.uturn.backward") { model.undo() }.keyboardShortcut("z").disabled(!model.canUndo)
            IconButton(title: model.isPlaying ? "Stop" : "Play", symbol: model.isPlaying ? "stop.fill" : "play.fill") { model.togglePlayback() }
                .keyboardShortcut(.space, modifiers: [])
        }
        .padding(4)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 13))
        .padding(16)
    }

    private var topBar: some View {
        HStack(spacing: 4) {
            IconButton(title: "Projects", symbol: "chevron.left") {
                if film.close() { close() }
            }
            Button { showsFilm = true } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.document.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(verbatim: "\(model.document.width) × \(model.document.height), \(model.document.fps) fps").font(.caption).foregroundStyle(Theme.dim).monospacedDigit()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .accessibilityHint("Opens film settings")
            IconButton(title: "Storyboard", symbol: "rectangle.split.3x1") { film.showStoryboard() }.padding(.leading, 6)
            if film.hasManyScenes { SceneMenu(film: film) }
            saveMark.padding(.leading, 8)
            Spacer(minLength: 12)
            IconButton(title: "Undo", symbol: "arrow.uturn.backward") { model.undo() }
                .keyboardShortcut("z").disabled(!model.canUndo && model.selection == nil && model.penShape == nil)
            IconButton(title: "Redo", symbol: "arrow.uturn.forward") { model.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!model.canRedo)
            divider
            Button { model.fitCanvas?() } label: {
                Text("\(model.zoomPercent)%").font(.footnote).monospacedDigit().frame(minWidth: 52, minHeight: 40).contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .keyboardShortcut("0")
            .accessibilityLabel("Fit canvas to screen")
            divider
            // Narrow windows get the same panels in a menu.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    ForEach(PanelKind.allCases) { kind in
                        IconButton(title: kind.title, symbol: kind.symbol, isOn: workspace.isOpen(kind)) { workspace.toggle(kind) }
                    }
                }
                Menu {
                    ForEach(PanelKind.allCases) { kind in
                        Toggle(isOn: Binding { workspace.isOpen(kind) } set: { _ in workspace.toggle(kind) }) { Label(kind.title, systemImage: kind.symbol) }
                    }
                } label: {
                    Image(systemName: "sidebar.right").font(.system(size: 17, weight: .medium)).foregroundStyle(Theme.text).frame(width: 40, height: 40).contentShape(Rectangle())
                }
                .accessibilityLabel("Panels")
            }
            .layoutPriority(-1)
            divider
            IconButton(title: "Full screen", symbol: "arrow.up.left.and.arrow.down.right") { workspace.isFullScreen = true }
                .keyboardShortcut("f", modifiers: [.command, .shift])
            IconButton(title: "Export", symbol: "square.and.arrow.up") {
                model.stop()
                model.finishSelection()
                showsExport = true
            }
            .keyboardShortcut("e")
        }
        .padding(.horizontal, 10)
        .frame(height: 54)
        .background(Theme.bar)
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
    }

    private var divider: some View { Theme.line.frame(width: 1, height: 24).padding(.horizontal, 6) }

    @ViewBuilder private var saveMark: some View {
        if model.saveState == .failed {
            Button("Not saved. Try again") { model.saveNow() }.font(.footnote.weight(.medium)).foregroundStyle(Theme.playhead)
        } else if model.saveState != .saved {
            Text("Saving…").font(.caption).foregroundStyle(Theme.dim)
        }
    }
}

/// A panel that can be dragged by its title and stays where it is put.
private struct ShowInPanelKey: EnvironmentKey { static let defaultValue: @MainActor (UUID) -> Void = { _ in } }
extension EnvironmentValues {
    /// Scrolls the panel a view sits in until the item with this id is at the top.
    var showInPanel: @MainActor (UUID) -> Void {
        get { self[ShowInPanelKey.self] }
        set { self[ShowInPanelKey.self] = newValue }
    }
}

struct FloatingPanel<Content: View>: View {
    let kind: PanelKind
    let workspace: Workspace
    let space: CGSize
    @ViewBuilder let content: Content
    @GestureState private var drag = CGSize.zero

    private let width: CGFloat = 288
    private var saved: CGSize { workspace.saved.offsets[kind.rawValue] ?? CGSize(width: kind == .layers || kind == .motion || kind == .shape || kind == .sound || kind == .rig || kind == .effects ? 0 : -300, height: 0) }

    private func clamp(_ o: CGSize) -> CGSize {
        CGSize(width: min(0, max(-(space.width - width - 24), o.width)), height: max(0, min(space.height - 80, o.height)))
    }

    var body: some View {
        let at = clamp(CGSize(width: saved.width + drag.width, height: saved.height + drag.height))
        VStack(spacing: 0) {
            HStack {
                Text(kind.title).font(.subheadline.weight(.semibold))
                Spacer()
                IconButton(title: "Close \(kind.title)", symbol: "xmark", size: 32) { workspace.toggle(kind) }
            }
            .padding(.leading, 14).padding(.trailing, 6)
            .frame(height: 42)
            .contentShape(Rectangle())
            .gesture(DragGesture(coordinateSpace: .global)
                .updating($drag) { v, s, _ in s = v.translation }
                .onEnded { v in
                    workspace.saved.offsets[kind.rawValue] = clamp(CGSize(width: saved.width + v.translation.width, height: saved.height + v.translation.height))
                    workspace.bringForward(kind)
                })
            Theme.line.frame(height: 1)
            ScrollViewReader { scroller in
                ScrollView { content.padding(14).environment(\.showInPanel) { id in withAnimation(.easeOut(duration: 0.2)) { scroller.scrollTo(id, anchor: .top) } } }
                    .scrollBounceBehavior(.basedOnSize)
            }
                .frame(maxHeight: max(120, space.height - at.height - 90))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: width)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.line))
        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
        .padding(12)
        .offset(at)
    }
}

struct SelectionBar: View {
    let model: StudioModel
    var body: some View {
        if model.selection != nil {
            HStack(spacing: 2) {
                IconButton(title: "Copy selection", symbol: "doc.on.doc") { model.copySelection() }
                IconButton(title: "Cut selection", symbol: "scissors") { model.cutSelection() }
                IconButton(title: "Duplicate selection", symbol: "plus.square.on.square") { model.duplicateSelection() }
                IconButton(title: "Flip left to right", symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right") { model.flipSelection(horizontal: true) }
                IconButton(title: "Flip top to bottom", symbol: "arrow.up.and.down.righttriangle.up.righttriangle.down") { model.flipSelection(horizontal: false) }
                IconButton(title: "Delete selection", symbol: "trash") { model.deleteSelection() }.keyboardShortcut(.delete, modifiers: [])
                Button("Cancel") { model.cancelSelection() }.keyboardShortcut(.escape, modifiers: []).padding(.horizontal, 12).frame(height: 40)
                Button("Done") { model.finishSelection() }.keyboardShortcut(.return, modifiers: [])
                    .fontWeight(.semibold).foregroundStyle(Theme.onAccent)
                    .padding(.horizontal, 16).frame(height: 40)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(PressStyle())
            .padding(5)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
            .shadow(color: .black.opacity(0.4), radius: 14, y: 5)
        } else if model.tool == .lasso || model.tool == .points && model.selectedShapes.isEmpty && model.simplifying == nil {
            HStack(spacing: 4) {
                if model.tool == .points {
                    Button("Simplify Points") { model.startSimplify() }.padding(.horizontal, 8).frame(height: 40)
                } else if !model.isVector {
                    Button("Select whole drawing") { model.selectAll() }.keyboardShortcut("a").padding(.horizontal, 8).frame(height: 40)
                }
                if Clipboard.shared.canPaste {
                    Button("Paste", systemImage: "doc.on.clipboard") { model.paste() }.padding(.horizontal, 8).frame(height: 40)
                } else if model.isVector && model.tool == .lasso {
                    Text("Circle shapes to pick them").foregroundStyle(Theme.dim).padding(.horizontal, 8)
                }
            }
                .buttonStyle(PressStyle())
                .padding(.horizontal, 8).frame(height: 48)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
        }
    }
}

struct ToolRail: View {
    @Bindable var model: StudioModel
    let workspace: Workspace
    /// In landscape there is less height, so tools sit in two columns with the sliders side by side.
    let isShort: Bool

    var body: some View {
        let sliders = isShort ? AnyLayout(HStackLayout(spacing: 2)) : AnyLayout(VStackLayout(spacing: 8))
        VStack(spacing: 8) {
            ScrollView(showsIndicators: false) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(42), spacing: 2), count: isShort ? 2 : 1), spacing: 2) {
                    ForEach(Tool.allCases.filter { (!$0.needsVector || model.isVector) && (!$0.needsRig || model.activeRig != nil) }, id: \.self) { tool in
                        IconButton(title: tool.title, symbol: tool.symbol, isOn: model.tool == tool, size: 42) { model.tool = tool }
                            .keyboardShortcut(tool.shortcut, modifiers: [])
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            sliders {
                VerticalSlider(title: "Size", value: $model.brush.size, range: Brush.sizeRange, curve: 2.5) { $0 < 10 ? String(format: "%.1f", $0) : "\(Int($0))" }
                VerticalSlider(title: "Opacity", value: $model.brush.opacity, range: 0.01...1, curve: 1) { "\(Int(($0 * 100).rounded()))%" }
            }
            Button { workspace.toggle(.color) } label: {
                RoundedRectangle(cornerRadius: 10).fill(Color(model.color))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.55), lineWidth: 2))
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Color")
        }
        .padding(.vertical, 10)
        .frame(width: isShort ? 100 : 58)
        .background(Theme.bar)
        .overlay(alignment: .trailing) { Theme.line.frame(width: 1) }
    }
}

struct VerticalSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let curve: Double
    let format: (Double) -> String
    @State private var isDragging = false
    private let height: CGFloat = 118

    private var position: Double { pow(max(0, (value - range.lowerBound) / (range.upperBound - range.lowerBound)), 1 / curve) }
    private func set(_ p: Double) { value = range.lowerBound + pow(min(max(p, 0), 1), curve) * (range.upperBound - range.lowerBound) }

    var body: some View {
        VStack(spacing: 4) {
            ZStack(alignment: .bottom) {
                Capsule().fill(Theme.raised)
                Capsule().fill(isDragging ? Theme.accent : Theme.dim).frame(height: max(16, height * position))
            }
            .frame(width: 16, height: height)
            .frame(width: 44)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { isDragging = true; set(1 - Double($0.location.y / height)) }
                .onEnded { _ in isDragging = false })
            Text(format(value)).font(.caption2).monospacedDigit().foregroundStyle(isDragging ? Theme.text : Theme.dim)
        }
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue(format(value))
        .accessibilityAdjustableAction { set(position + ($0 == .increment ? 0.05 : -0.05)) }
    }
}
