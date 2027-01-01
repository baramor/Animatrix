import Observation
import QuartzCore
import SwiftUI

enum Tool: Hashable, CaseIterable {
    case brush, eraser, fill, eyedropper, lasso, move, pen, points, line, rectangle, ellipse, text, bones, pose, weights

    var title: String {
        switch self {
        case .brush: return "Brush"
        case .eraser: return "Eraser"
        case .fill: return "Fill"
        case .eyedropper: return "Eyedropper"
        case .lasso: return "Lasso and transform"
        case .move: return "Move and animate"
        case .bones: return "Edit bones"
        case .pose: return "Pose"
        case .weights: return "Paint weights"
        case .pen: return "Pen"
        case .points: return "Edit points"
        case .line: return "Line"
        case .rectangle: return "Rectangle"
        case .ellipse: return "Ellipse"
        case .text: return "Text"
        }
    }
    var symbol: String {
        switch self {
        case .brush: return "paintbrush.pointed"
        case .eraser: return "eraser"
        case .fill: return "drop.fill"
        case .eyedropper: return "eyedropper"
        case .lasso: return "lasso"
        case .move: return "arrow.up.and.down.and.arrow.left.and.right"
        case .pen: return "point.topleft.down.to.point.bottomright.curvepath.fill"
        case .bones: return "point.3.connected.trianglepath.dotted"
        case .pose: return "figure.wave"
        case .weights: return "paintbrush"
        case .points: return "cursorarrow"
        case .line: return "line.diagonal"
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .text: return "textformat"
        }
    }
    var shortcut: KeyEquivalent {
        switch self {
        case .brush: return "b"
        case .eraser: return "e"
        case .fill: return "g"
        case .eyedropper: return "i"
        case .lasso: return "s"
        case .move: return "v"
        case .pen: return "p"
        case .bones: return "j"
        case .pose: return "h"
        case .weights: return "w"
        case .points: return "a"
        case .line: return "l"
        case .rectangle: return "r"
        case .ellipse: return "o"
        case .text: return "t"
        }
    }
    /// Only offered on vector layers.
    var needsVector: Bool { self == .pen || self == .points }
    /// Only offered on layers with a rig.
    var needsRig: Bool { self == .bones || self == .pose || self == .weights }
    var shape: ShapeKind? {
        switch self {
        case .line: return .line
        case .rectangle: return .rectangle
        case .ellipse: return .ellipse
        default: return nil
        }
    }
}

/// What the move tool and motion panel act on.
enum MotionTarget: Hashable {
    case layer(UUID)
    case group(UUID)
    /// Nil is the first camera.
    case camera(UUID?)
    case rig(UUID)
    case effect(EffectOwner, UUID)

    var isCamera: Bool { if case .camera = self { return true } else { return false } }
}

struct Selection {
    var drawing: UUID
    var layer: UUID
    var bounds: CGRect
    var transform = CGAffineTransform.identity
    /// It came from the clipboard, so it isn't part of the drawing yet.
    var isPasted = false
    /// The cell was empty, so putting it down makes a drawing.
    var isNew = false
}

/// A shape just drawn, whose points can still be moved.
struct ShapeDraft {
    var shape: VShape
    var pressure = 1.0
    var brush: Brush
    var paint: Paint
    var frame: Int
    /// On vector layers the shape is already there to edit.
    var isVector = false
    var isChanged = false
}

/// Everything about one open project. Views read it; the canvas draws from it.
@MainActor
@Observable
final class StudioModel {
    private(set) var document: AnimDocument
    private(set) var currentFrame = 0
    private(set) var activeLayerID: UUID

    var tool: Tool = .brush { didSet { if oldValue != tool { toolChanged(from: oldValue) } } }
    var color = RGBA(r: 0.11, g: 0.12, b: 0.15)
    var brushes: [Brush] { didSet { Settings.save(brushes, "brushes") } }
    var brushID: UUID { didSet { Settings.save(brushID, "brushID") } }
    var eraser: Brush { didSet { Settings.save(eraser, "eraser") } }
    var recentColors: [RGBA] { didSet { Settings.save(recentColors, "recentColors") } }
    var swatches: [RGBA] { didSet { Settings.save(swatches, "swatches") } }

    var onion: OnionSettings { didSet { Settings.save(onion, "onion"); canvasChanged() } }
    var symmetry: Symmetry = .off { didSet { viewDirty = true } }
    var gridSpacing = 0.0 { didSet { viewDirty = true } }
    var fingerDraws: Bool { didSet { Settings.save(fingerDraws, "fingerDraws") } }
    var evenShapes = false
    /// Holding still at the end of a stroke turns it into a clean shape.
    var quickShapes = true { didSet { Settings.save(quickShapes, "quickShapes") } }
    var fillTolerance = 0.15
    var fillUsesAllLayers = true
    var fillScope: FillScope = Settings.load("fillScope") ?? .one { didSet { Settings.save(fillScope, "fillScope") } }
    var fillGap: GapSize = Settings.load("fillGap") ?? .medium { didSet { Settings.save(fillGap, "fillGap") } }
    /// Color goes on a layer of its own beneath the lines.
    var fillsUnder: Bool = Settings.load("fillsUnder") ?? true { didSet { Settings.save(fillsUnder, "fillsUnder") } }
    /// Frames each new drawing is held for.
    var newDrawingLength: Int { didSet { Settings.save(newDrawingLength, "newDrawingLength") } }

    private(set) var isPlaying = false
    var loops = true
    var speed = 1.0
    private(set) var droppedFrames = 0

    var selection: Selection?
    /// The last shape drawn, until something else changes.
    var shapeDraft: ShapeDraft?
    /// A painted shape whose points are being moved.
    var quickEdit: ShapeDraft? { didSet { viewDirty = true } }
    @ObservationIgnored var quickEditDirty = false
    /// The text whose words are being typed.
    var textEdit: UUID? { didSet { viewDirty = true } }
    @ObservationIgnored var isNewText = false
    var simplifying: SimplifyJob? { didSet { viewDirty = true } }
    @ObservationIgnored var edgeOrigin: AnimLayer?
    var activeCameraID: UUID?
    /// The motion panel and move tool work on the camera instead of the active layer.
    var editsCamera = false { didSet { viewDirty = true } }
    /// Shows the finished picture instead of the whole page.
    var looksThroughCamera = false { didSet { if looksThroughCamera != oldValue { finishSelection(); canvasChanged(); fitCanvas?() } } }
    var showsTrail = true { didSet { viewDirty = true } }
    private(set) var canUndo = false
    private(set) var canRedo = false
    private(set) var thumbnails: [UUID: UIImage] = [:]
    private(set) var notice: String?
    private(set) var saveState = SaveState.saved
    var hasCopiedDrawing = false
    var zoomPercent = 100

    enum SaveState { case saved, waiting, saving, failed }

    @ObservationIgnored let renderer: Renderer
    @ObservationIgnored let store: ProjectStore
    /// The canvas view redraws when either of these is set.
    @ObservationIgnored var compositeDirty = true
    @ObservationIgnored var viewDirty = true
    @ObservationIgnored var fitCanvas: (() -> Void)?
    /// Tells the film that this scene's length or picture may have changed.
    @ObservationIgnored var onSave: (() -> Void)?
    /// Reaches the film's other scenes, for changes that apply everywhere.
    @ObservationIgnored var otherScenes: OtherScenes?
    @ObservationIgnored private var history = History()
    @ObservationIgnored private var centerCache: (drawing: UUID, revision: Int, center: CGPoint?)?
    @ObservationIgnored private var editStart: AnimDocument?
    @ObservationIgnored private var copied: TileMap?
    @ObservationIgnored private var clock: PlaybackClock?
    @ObservationIgnored private var playStart = 0.0
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var pendingSave: PendingSave?
    /// One line for every film, so files are always written in order.
    nonisolated private static let writer = DispatchQueue(label: "animatrix.save", qos: .utility)
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var thumbnailVersions: [UUID: Int] = [:]

    init(loaded: ProjectStore.Loaded, store: ProjectStore) throws {
        document = loaded.document
        self.store = store
        renderer = try Renderer(width: loaded.document.width, height: loaded.document.height, tiles: loaded.tiles)
        activeLayerID = loaded.document.layers.last?.id ?? UUID()
        // Brushes added in later versions join the ones already saved.
        var kept: [Brush] = Settings.load("brushes") ?? Brush.presets
        if (Settings.load("brushSet") ?? 1) < 2 {
            kept += Brush.presets.filter { p in p.id != Brush.stable(100) && !kept.contains { $0.id == p.id } }
            Settings.save(kept, "brushes")
            Settings.save(2, "brushSet")
        }
        brushes = kept
        brushID = Settings.load("brushID") ?? Brush.presets[1].id
        eraser = Settings.load("eraser") ?? Brush.eraser
        recentColors = Settings.load("recentColors") ?? []
        swatches = Settings.load("swatches") ?? Settings.starterSwatches
        onion = Settings.load("onion") ?? OnionSettings()
        fingerDraws = Settings.load("fingerDraws") ?? true
        newDrawingLength = Settings.load("newDrawingLength") ?? 2
        scrubsSound = Settings.load("scrubsSound") ?? true
        savedRigs = Settings.load("savedRigs") ?? []
        savedEffects = Settings.load("savedEffects") ?? []
        quickShapes = Settings.load("quickShapes") ?? true
        savedVectors = document.vectors
        refreshThumbnails(document.drawingIDs)
        loadSounds()
        if loaded.lostDrawings > 0 {
            show("\(loaded.lostDrawings) damaged drawing\(loaded.lostDrawings == 1 ? "" : "s") could not be read and will appear blank.")
        } else if loaded.usedBackup {
            show("The last save was interrupted, so this opened from the previous one.")
        }
    }

    /// Set while something on the timeline is held, so a swipe doesn't also scrub.
    @ObservationIgnored var isTimelineBusy = false
    /// Set while a finger is scrubbing, so the timeline doesn't also scroll itself.
    @ObservationIgnored var isScrubbing = false

    // MARK: Groups and picked drawings

    /// Movement, effects and bones act on this group instead of a single layer.
    var activeGroupID: UUID? { didSet { if activeGroupID != oldValue { canvasChanged() } } }
    var activeGroup: LayerGroup? { document.group(activeGroupID) }
    /// Tapping drawings on the timeline picks them instead of going to them.
    var picksDrawings = false { didSet { if !picksDrawings && !pickedDrawings.isEmpty { pickedDrawings = [] } } }
    var pickedDrawings: Set<UUID> = []
    /// Drawings following the finger, and where each set off.
    var carriedFrom: [UUID: Int] = [:]
    /// How far the finger has taken them, in points. Only the drawings it holds read this.
    var carriedBy = 0.0
    /// Box being swiped over the timeline.
    var marquee: CGRect?
    @ObservationIgnored var carryOrigin: AnimDocument?
    @ObservationIgnored var copiedRun: CopiedRun?
    @ObservationIgnored var boxes: (revision: Int, all: [UUID: CGRect?]) = (-1, [:])
    @ObservationIgnored weak var timelineTouch: TimelineScrubber.ScrubView?

    // MARK: Effect state

    /// Turning this off speeds up drawing and shows the artwork as drawn. Exports always have effects.
    var showsEffects = true { didSet { canvasChanged() } }
    /// The effects panel works on the finished picture instead of the active layer.
    var stylesPicture = false
    var copiedEffects: [Effect] = []
    var savedEffects: [SavedEffects] { didSet { Settings.save(savedEffects, "savedEffects") } }

    // MARK: Background work

    /// Set while in-betweens or tracing are being made.
    var busy: Busy?
    @ObservationIgnored var workTask: Task<Void, Never>?

    // MARK: Mask and guide state

    /// Painting goes to the active layer's mask instead of its artwork.
    var wantsMask = false { didSet { if wantsMask != oldValue { finishSelection(); finishPen(); deselectShapes(); canvasChanged() } } }
    var isMasking: Bool { wantsMask && activeLayer?.mask != nil }
    /// Drags on the canvas move vanishing points.
    var movesGuides = false { didSet { viewDirty = true } }
    /// Where strokes go: the drawing under the playhead, or the mask.
    var paintTarget: UUID? { isMasking ? activeLayer?.mask?.drawing : activeExposure?.drawing }

    // MARK: Rig state

    var selectedBone: UUID? { didSet { viewDirty = true } }
    /// Dragging in the bone tool adds bones; otherwise it adjusts joints.
    var addsBones = true
    /// Dragging a hand or foot bends the whole limb.
    var bendsLimbs = true
    var paintsWeightAway = false
    var weightRadius = 40.0
    /// The rigged layer is shown unbent so it can be drawn on.
    var showsRest = false { didSet { if showsRest != oldValue { canvasChanged() } } }
    var savedRigs: [SavedRig] { didSet { Settings.save(savedRigs, "savedRigs") } }

    // MARK: Sound state

    var sounds: [String: Sound] = [:]
    var selectedClipID: UUID?
    var isLoadingSound = false
    var isListening = false
    var isRecording = false
    var recordingLevel = 0.0
    var scrubsSound: Bool { didSet { Settings.save(scrubsSound, "scrubsSound") } }
    @ObservationIgnored let soundPlayer = SoundPlayer()
    @ObservationIgnored let recorder = VoiceRecorder()
    @ObservationIgnored var recordingStart = 0

    // MARK: Vector state

    /// Shapes picked with the point tool.
    var selectedShapes: Set<UUID> = [] { didSet { viewDirty = true } }
    var selectedNode: Int? { didSet { viewDirty = true } }
    /// Path being placed with the pen.
    var penShape: VShape? { didSet { viewDirty = true } }
    var fillsNewShapes = false
    @ObservationIgnored private var savedVectors: [UUID: VectorArt] = [:]
    @ObservationIgnored private var copiedArt: VectorArt?

    // MARK: Lookups

    var activeLayerIndex: Int? { document.index(of: activeLayerID) }
    var activeLayer: AnimLayer? { activeLayerIndex.map { document.layers[$0] } }
    var activeExposure: Exposure? { activeLayer?.exposure(at: currentFrame) }
    var isErasing: Bool { tool == .eraser }

    /// The brush the current tool paints with. Setting it updates the saved preset.
    var brush: Brush {
        get { isErasing ? eraser : (brushes.first { $0.id == brushID } ?? brushes.first ?? Brush.presets[0]) }
        set {
            if isErasing { eraser = newValue } else if let i = brushes.firstIndex(where: { $0.id == newValue.id }) { brushes[i] = newValue }
        }
    }

    func canvasChanged() { compositeDirty = true }

    /// From the active layer's own pixels to the page, at the current frame.
    var activeMatrix: CGAffineTransform {
        // Only moving and posing act on the whole group; drawing always goes on a layer.
        if let g = activeGroupID, tool == .move || tool.needsRig { return CGAffineTransform(document.groupMatrix(g, at: Double(currentFrame))) }
        return activeLayer.map { CGAffineTransform(document.layerMatrix($0, at: Double(currentFrame))) } ?? .identity
    }

    func show(_ message: String) {
        notice = message
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            if !Task.isCancelled { self?.notice = nil }
        }
    }

    // MARK: Editing and undo

    /// Makes one undoable document change.
    func edit(_ name: String, _ change: (inout AnimDocument) -> Void) {
        finishSelection()
        let before = editStart ?? document
        editStart = nil
        var after = document
        change(&after)
        record(name, before: before, after: after, patches: [])
    }

    /// For sliders: changes show at once, and the whole drag becomes one undo step.
    func editLive(_ change: (inout AnimDocument) -> Void) {
        finishQuickEdit()
        if editStart == nil { editStart = document }
        // Work on a copy: `change` may read the model, which is fatal while `document` itself is being modified.
        var next = document
        change(&next)
        next.settle(from: document, near: activeLayerID)
        document = next
        canvasChanged()
    }

    func endLiveEdit(_ name: String) {
        guard let before = editStart else { return }
        editStart = nil
        record(name, before: before, after: document, patches: [])
    }

    /// Puts things back when a drag turns out to be a gesture.
    func cancelLiveEdit() {
        guard let before = editStart else { return }
        editStart = nil
        document = before
        canvasChanged()
    }

    func record(_ name: String, before: AnimDocument, after: AnimDocument, patches: [PixelPatch]) {
        var after = after
        after.settle(from: before, near: activeLayerID)
        guard before != after || !patches.isEmpty else { return }
        let redrawn = Self.redrawn(before, after)
        document = after
        history.push(UndoStep(name: name, documentBefore: before, documentAfter: after, patches: patches))
        changed(patches.map(\.drawing) + redrawn)
    }

    /// Vector drawings that differ between two versions of the film.
    private static func redrawn(_ a: AnimDocument, _ b: AnimDocument) -> [UUID] {
        Set(a.vectors.keys).union(b.vectors.keys).filter { a.vectors[$0] != b.vectors[$0] }
    }

    private func changed(_ drawings: [UUID]) {
        shapeDraft = nil
        if activeLayer?.mask == nil { wantsMask = false }
        if document.perspective == nil { movesGuides = false }
        if document.camera == nil { editsCamera = false; looksThroughCamera = false }
        if document.index(of: activeLayerID) == nil { activeLayerID = document.layers.last?.id ?? UUID() }
        if let g = activeGroupID, activeLayer?.group != g { activeGroupID = nil }
        if !pickedDrawings.isEmpty {
            let left = pickedDrawings.intersection(document.layers.filter(document.canPick).flatMap(\.exposures).map(\.id))
            if left != pickedDrawings { pickedDrawings = left }
        }
        soundPlayer.prepare(document, sounds)
        if selectedClipID != nil && selectedClip == nil { selectedClipID = nil }
        checkVectorSelection()
        if let t = textEdit, activeArt?.index(of: t) == nil { textEdit = nil }
        if (tool.needsVector && !isVector) || (tool.needsRig && activeRig == nil) { tool = .brush }
        if let b = selectedBone, activeRig?.bone(b) == nil { selectedBone = nil }
        canUndo = history.canUndo
        canRedo = history.canRedo
        currentFrame = max(0, currentFrame)
        canvasChanged()
        refreshThumbnails(Set(drawings))
        scheduleSave()
    }

    func undo() {
        if quickEdit != nil { cancelQuickEdit(); return }
        if simplifying != nil { cancelSimplify(); return }
        finishText()
        if selection != nil { cancelSelection(); return }
        if penShape != nil { undoPenPoint(); return }
        stop()
        guard let step = history.undo() else { return }
        for p in step.patches.reversed() { renderer.apply(p, undo: true) }
        let redrawn = Self.redrawn(document, step.documentBefore)
        document = step.documentBefore
        currentFrame = min(currentFrame, document.frameCount - 1)
        changed(step.patches.map(\.drawing) + redrawn)
    }

    func redo() {
        if quickEdit != nil || simplifying != nil { return }
        finishText()
        stop()
        guard selection == nil, let step = history.redo() else { return }
        for p in step.patches { renderer.apply(p, undo: false) }
        let redrawn = Self.redrawn(document, step.documentAfter)
        document = step.documentAfter
        currentFrame = min(currentFrame, document.frameCount - 1)
        changed(step.patches.map(\.drawing) + redrawn)
    }

    // MARK: Painting

    /// Says why the active layer can't be painted on, if it can't.
    func canPaint() -> Bool {
        if looksThroughCamera { show("Leave the camera view to draw."); return false }
        guard let layer = activeLayer else { show("Add a layer to draw on."); return false }
        if document.isLocked(layer) { show("“\(layer.isLocked ? layer.name : document.group(of: layer)!.name)” is locked."); return false }
        if !document.isShown(layer) { show("“\(layer.isVisible ? document.group(of: layer)!.name : layer.name)” is hidden."); return false }
        if activeGroupID != nil {
            if tool == .weights { show("Pick a layer in the group to paint its weights."); return false }
            if tool.needsRig { return true }
            // Drawing carries on with the layer.
            activeGroupID = nil
        }
        if isMasking { return true }
        if layer.isVideo { show("“\(layer.name)” is a video. Pick another layer to draw over it."); return false }
        // Artwork is drawn in its rest pose; paint on a bent picture would land in the wrong place.
        if !tool.needsRig, !showsRest, let rig = activeRig, !rig.pose(at: Double(currentFrame)).isRest {
            showsRest = true
            show("Showing the rest pose so you can draw. Pick the Pose tool to see it posed again.")
            return false
        }
        return true
    }

    var currentPaint: Paint {
        let b = brush
        if isMasking { return Paint(color: .white, opacity: b.opacity, wetEdge: b.wetEdge, mode: isErasing ? .erase : .paint) }
        let mode: Paint.Mode = isErasing ? .erase : (activeLayer?.alphaLock == true ? .paintInsideAlpha : .paint)
        return Paint(color: color, opacity: b.opacity, wetEdge: b.wetEdge, mode: mode)
    }

    /// Runs a pixel change on the drawing under the playhead, creating the drawing if the cell is empty.
    @discardableResult
    func paint(_ name: String, _ work: (UUID) -> PixelPatch?) -> Bool {
        guard let index = activeLayerIndex else { return false }
        let before = document
        var after = document
        let drawing: UUID
        if isMasking, let mask = activeLayer?.mask {
            drawing = mask.drawing
        } else if let e = activeExposure {
            drawing = e.drawing
        } else {
            drawing = UUID()
            after.layers[index].addDrawing(drawing, at: currentFrame, length: newDrawingLength)
        }
        guard let patch = work(drawing) else { canvasChanged(); return false }
        if !isErasing && !isMasking { noteColor() }
        record(name, before: before, after: after, patches: [patch])
        return true
    }

    func noteColor() {
        guard recentColors.first != color else { return }
        recentColors.removeAll { $0 == color }
        recentColors.insert(color, at: 0)
        if recentColors.count > 14 { recentColors.removeLast(recentColors.count - 14) }
    }

    // MARK: Masks

    func addMask() {
        guard let i = activeLayerIndex, document.layers[i].mask == nil else { return }
        if document.isLocked(document.layers[i]) { show("“\(document.layers[i].name)” is locked."); return }
        edit("Add Mask") { $0.layers[i].mask = LayerMask() }
        if tool != .eraser { tool = .brush }
        wantsMask = true
    }

    func swapMask() {
        guard let mask = activeLayer?.mask, let patch = renderer.swapMask(mask.drawing) else { return }
        record("Swap Mask", before: document, after: document, patches: [patch])
    }

    /// Makes a brush tip from the drawing under the playhead.
    func tipFromDrawing() {
        finishSelection()
        guard !isVector, let d = activeExposure?.drawing, let image = renderer.picture(of: d) else { show("Go to a painted drawing first."); return }
        useTip(image)
    }

    func useTip(_ image: CGImage) {
        do {
            guard let name = try BrushTips.add(image) else { show("That picture is blank, so it can't be a brush tip."); return }
            brush.tip = name
        } catch { show("The brush tip could not be saved: \(error.localizedDescription)") }
    }

    func pickColor(at p: CGPoint) {
        let x = Int(p.x.rounded(.down)), y = Int(p.y.rounded(.down))
        guard x >= 0, y >= 0, x < document.width, y < document.height else { return }
        let px = renderer.pixels(document, frame: currentFrame)
        canvasChanged()
        let i = (y * document.width + x) * 4
        guard px[i + 3] > 0 else { return }
        let a = Double(px[i + 3])
        color = RGBA(r: min(1, Double(px[i]) / a), g: min(1, Double(px[i + 1]) / a), b: min(1, Double(px[i + 2]) / a))
    }

    // MARK: Selection

    func select(_ path: CGPath) {
        guard canPaint(), let e = activeExposure else { return }
        if isMasking { show("The lasso works on artwork. Leave the mask to use it."); return }
        if isVector { selectShapes(in: path); return }
        guard let bounds = renderer.lift(path, from: e.drawing) else { show("Nothing drawn inside that loop."); return }
        selection = Selection(drawing: e.drawing, layer: activeLayerID, bounds: bounds)
        transformSelection { _ in }
    }

    func selectAll() {
        select(CGPath(rect: CGRect(x: 0, y: 0, width: document.width, height: document.height), transform: nil))
    }

    func transformSelection(_ change: (inout CGAffineTransform) -> Void) {
        guard var s = selection else { return }
        change(&s.transform)
        selection = s
        renderer.previewTransform(s.transform, layer: s.layer)
        canvasChanged()
    }

    /// Flips around the middle of the selection as it sits now.
    func flipSelection(horizontal: Bool) {
        guard let s = selection else { return }
        let c = CGPoint(x: s.bounds.midX, y: s.bounds.midY).applying(s.transform)
        transformSelection {
            $0 = $0.concatenating(CGAffineTransform(translationX: -c.x, y: -c.y))
                .concatenating(CGAffineTransform(scaleX: horizontal ? -1 : 1, y: horizontal ? 1 : -1))
                .concatenating(CGAffineTransform(translationX: c.x, y: c.y))
        }
    }

    func finishSelection() {
        finishQuickEdit()
        finishSimplify()
        finishText()
        guard let s = selection else { return }
        selection = nil
        if s.isPasted { putDown(s); return }
        if s.transform.isIdentity { renderer.cancelTransform(); canvasChanged(); return }
        guard let patch = renderer.commitTransform(s.transform, to: s.drawing) else { canvasChanged(); return }
        record("Transform", before: document, after: document, patches: [patch])
    }

    func deleteSelection() {
        guard let s = selection else { return }
        if s.isPasted { cancelSelection(); return }
        selection = nil
        guard let patch = renderer.commitTransform(nil, to: s.drawing) else { canvasChanged(); return }
        record("Delete Selection", before: document, after: document, patches: [patch])
    }

    func cancelSelection() {
        guard selection != nil else { return }
        selection = nil
        renderer.cancelTransform()
        canvasChanged()
    }

    private func toolChanged(from old: Tool) {
        finishSelection()
        if old == .pen { finishPen() }
        if old == .points && tool != .text || old == .text && tool != .points { deselectShapes() }
        if tool.needsRig || tool == .move { showsRest = false }
        if tool.needsRig || tool.needsVector || tool == .move || tool == .lasso { wantsMask = false }
        movesGuides = false
        if tool.needsRig || old.needsRig { canvasChanged() }
        if tool.needsRig && activeRig == nil { tool = .brush; show("Add a rig in the Rig panel first.") }
        if tool.needsVector && !isVector { tool = .brush; show("That tool works on vector layers. Add one in the Layers panel.") }
        viewDirty = true
    }

    // MARK: Moving through time

    func go(to frame: Int) {
        let frame = max(0, frame)
        guard frame != currentFrame else { return }
        finishSelection()
        finishPen()
        deselectShapes()
        shapeDraft = nil
        currentFrame = frame
        canvasChanged()
    }

    func step(_ delta: Int) {
        stop()
        let count = document.frameCount
        go(to: ((currentFrame + delta) % count + count) % count)
    }

    /// Jumps to the start of the next or previous drawing on the active layer.
    func jump(_ direction: Int) {
        stop()
        guard let starts = activeLayer?.exposures.map(\.start) else { return }
        if let f = direction > 0 ? starts.first(where: { $0 > currentFrame }) : starts.last(where: { $0 < currentFrame }) { go(to: f) }
    }

    func togglePlayback() { isRecording ? finishRecording() : (isPlaying ? stop() : play()) }

    /// Drags the playhead, with a blip of sound at each frame.
    func scrub(to frame: Int) {
        guard max(0, frame) != currentFrame else { return }
        go(to: frame)
        if scrubsSound && !isRecording { soundPlayer.scrub(document, sounds, frame: currentFrame) }
    }

    func play(silently: Bool = false) {
        finishSelection()
        let range = document.activeRange
        guard range.count > 1 else { show("Add another drawing to play."); return }
        var needed: [UUID] = [], seen = Set<UUID>()
        for frame in range.first...range.last {
            for layer in document.layers where document.isShown(layer) {
                if let d = layer.exposure(at: frame)?.drawing, seen.insert(d).inserted { needed.append(d) }
            }
        }
        renderer.prewarm(Array(needed.prefix(document.layers.count + 24)))
        showsRest = false
        finishPen()
        deselectShapes()
        let start = !loops && currentFrame >= range.last ? range.first : currentFrame
        let repeats = loops && !silently
        let clock = PlaybackClock(range: range, startFrame: start, fps: Double(document.fps) * speed, loops: repeats)
        self.clock = clock
        let heard = silently ? nil : soundPlayer.play(document, sounds, range: range, from: clock.startFrame, loops: repeats, speed: speed)
        playStart = heard ?? CACurrentMediaTime()
        droppedFrames = 0
        isPlaying = true
        canvasChanged()
    }

    func stop() {
        guard isPlaying else { return }
        isPlaying = false
        clock = nil
        soundPlayer.stop()
        canvasChanged()
    }

    /// Called by the canvas on every screen refresh.
    func tick() {
        if isRecording { recordingLevel = recorder.level }
        guard isPlaying, var c = clock else { return }
        let frame = c.advance(to: CACurrentMediaTime() - playStart)
        clock = c
        if droppedFrames != c.dropped { droppedFrames = c.dropped }
        guard let frame else { stop(); return }
        if frame != currentFrame {
            currentFrame = frame
            canvasChanged()
        }
        warmAhead()
    }

    /// Unpacks the next second of drawings a few at a time, so long films start at once and don't stutter.
    private func warmAhead() {
        let range = document.activeRange, layers = document.layers.filter(document.isShown)
        var seen = 0, last: [UUID?] = Array(repeating: nil, count: layers.count)
        for step in 1...max(1, document.fps) {
            var frame = currentFrame + step
            if frame > range.last { if loops { frame = range.first + (frame - range.last - 1) % range.count } else { return } }
            for (i, layer) in layers.enumerated() {
                guard let d = layer.exposure(at: frame)?.drawing, last[i] != d else { continue }
                last[i] = d
                seen += 1
                if seen > renderer.readyLimit { return }
                if renderer.isReady(d) { continue }
                if !renderer.warm(d) { return }
            }
        }
    }

    // MARK: Drawings on the timeline

    /// `copying` duplicates artwork from one drawing to another; `art` sets vector artwork.
    private func editActiveLayer(_ name: String, copying: [UUID: UUID] = [:], art: [UUID: VectorArt] = [:], _ change: (inout AnimLayer) -> Void) {
        stop()
        guard let i = activeLayerIndex else { return }
        if document.isLocked(document.layers[i]) { show("“\(document.layers[i].name)” is locked."); return }
        for (from, to) in copying where !isVector { renderer.copyDrawing(from: from, to: to) }
        smoothly { edit(name) {
            for (from, to) in copying { $0.vectors[to] = $0.vectors[from] }
            for (id, a) in art { $0.vectors[id] = a }
            change(&$0.layers[i])
        } }
    }

    func addDrawing() {
        if activeLayer?.isVideo == true { show("This is a video layer. Pick the layer you're drawing on first."); return }
        var start = currentFrame
        editActiveLayer("Add Drawing") { start = $0.addDrawing(UUID(), at: currentFrame, length: newDrawingLength) }
        go(to: start)
    }

    func duplicateDrawing() {
        finishSelection()
        guard let e = activeExposure else { return }
        let copy = UUID()
        var start = currentFrame
        editActiveLayer("Duplicate Drawing", copying: [e.drawing: copy]) {
            start = $0.addDrawing(copy, at: currentFrame, length: e.length)
        }
        refreshThumbnails([copy])
        go(to: start)
    }

    func copyDrawing() {
        finishSelection()
        guard let e = activeExposure else { return }
        copied = isVector ? nil : renderer.tiles[e.drawing] ?? [:]
        copiedArt = isVector ? document.vectors[e.drawing] ?? VectorArt() : nil
        copiedRun = nil
        hasCopiedDrawing = true
        show("Drawing copied.")
    }

    func pasteDrawing() {
        if copiedRun != nil { pasteRun(); return }
        let id = UUID()
        var start = currentFrame
        if isVector && copiedArt == nil { show("That drawing is painted, so it can't go on a vector layer."); return }
        guard copied != nil || copiedArt != nil else { return }
        if activeLayer?.isVideo == true { show("Pick another layer to paste onto."); return }
        editActiveLayer("Paste Drawing", art: isVector ? copiedArt.map { [id: $0] } ?? [:] : [:]) {
            if !isVector { if let copiedArt { renderer.paintArt(copiedArt, into: id) } else if let copied { renderer.setTiles(copied, for: id) } }
            start = $0.addDrawing(id, at: currentFrame, length: newDrawingLength)
        }
        refreshThumbnails([id])
        go(to: start)
    }

    func deleteDrawing(leavingGap: Bool = false) {
        finishSelection()
        guard let e = activeExposure else { return }
        editActiveLayer("Delete Drawing") { $0.removeExposure(e.id, closingGap: !leavingGap) }
        if currentFrame >= document.frameCount { go(to: document.frameCount - 1) }
    }

    func splitHold() {
        finishSelection()
        guard let e = activeExposure, e.start < currentFrame else { show("Move the playhead inside a held drawing to split it."); return }
        let copy = UUID()
        // Splitting a morph keeps the in-between shape as a drawing of its own.
        let between = activeLayer.flatMap { $0.isVector ? document.art($0, at: currentFrame) : nil }
        editActiveLayer("Split Hold", copying: [e.drawing: copy], art: between.map { [copy: $0] } ?? [:]) {
            _ = $0.splitHold(at: currentFrame, newDrawing: copy)
        }
        refreshThumbnails([copy])
    }

    func changeHold(by delta: Int) {
        guard let e = activeExposure else { return }
        editActiveLayer("Change Hold") { $0.setLength(of: e.id, to: e.length + delta) }
    }

    func retime(_ n: Int) { editActiveLayer("Retime Layer") { $0.retime(framesPerDrawing: n) } }
    func repeatCycle(_ n: Int) { editActiveLayer("Repeat Cycle") { $0.repeatCycle(times: n) } }

    /// Drags one end of a drawing by whole frames from where it was, showing the result at once.
    func dragEdge(_ id: UUID, in layer: UUID, isStart: Bool, by frames: Int, keepsOthers: Bool) {
        if edgeOrigin == nil {
            stop()
            finishSelection()
            finishPen()
        }
        guard let i = document.index(of: layer), !document.isLocked(document.layers[i]) else { return }
        let origin = edgeOrigin ?? document.layers[i]
        guard origin.id == layer, let e = origin.exposures.first(where: { $0.id == id }) else { return }
        edgeOrigin = origin
        var next = origin
        if isStart { next.dragStart(of: id, to: e.start + frames, keepsOthers: keepsOthers) } else { next.dragEnd(of: id, to: e.end + frames, keepsOthers: keepsOthers) }
        if next.exposures != document.layers[i].exposures { editLive { $0.layers[i].exposures = next.exposures } }
    }

    /// Lets go of an edge. `wanted` is how far the finger went, to explain a drawing that couldn't grow.
    func endEdge(_ id: UUID, isStart: Bool, wanted: Int, keepsOthers: Bool) {
        guard let origin = edgeOrigin else { return }
        edgeOrigin = nil
        let old = origin.exposures.first { $0.id == id }, wasInside = old?.contains(currentFrame) ?? false
        endLiveEdit("Change Length")
        guard let e = document.index(of: origin.id).flatMap({ document.layers[$0].exposures.first { $0.id == id } }) else { return }
        // Stay on the drawing that was changed.
        if wasInside && !e.contains(currentFrame) { go(to: min(max(currentFrame, e.start), e.end - 1)) }
        if keepsOthers, old?.length == e.length, isStart ? wanted < 0 : wanted > 0 {
            show(isStart && e.start == 0 ? "It already starts with the film." : "It stops at the drawing next to it. Drag without pausing to move that one too.")
        }
    }

    func cancelEdge() {
        guard edgeOrigin != nil else { return }
        edgeOrigin = nil
        cancelLiveEdit()
    }

    func deleteExposure(_ id: UUID, in layer: UUID, leavingGap: Bool = false) {
        guard let i = document.index(of: layer) else { return }
        if document.isLocked(document.layers[i]) { show("“\(document.layers[i].name)” is locked."); return }
        stop()
        smoothly { edit("Delete Drawing") { $0.layers[i].removeExposure(id, closingGap: !leavingGap) } }
        if currentFrame >= document.frameCount { go(to: document.frameCount - 1) }
    }

    /// Clears every movement key from a layer, the camera or a rig.
    func deleteAllKeys(of target: MotionTarget) {
        editMotion("Delete All Keys", of: target) { $0.keys = [] }
        if currentFrame >= document.frameCount { go(to: document.frameCount - 1) }
    }

    func setRangeStart() {
        let last = max(currentFrame, document.activeRange.last)
        edit("Set Playback Range") { $0.playbackRange = FrameRange(first: currentFrame, last: last) }
    }
    func setRangeEnd() {
        let first = min(currentFrame, document.activeRange.first)
        edit("Set Playback Range") { $0.playbackRange = FrameRange(first: first, last: currentFrame) }
    }
    func clearRange() { edit("Clear Playback Range") { $0.playbackRange = nil } }

    // MARK: Motion

    var motionTarget: MotionTarget { editsCamera && document.camera != nil ? .camera(chosenCamera) : activeGroupID.map { .group($0) } ?? .layer(activeLayerID) }
    /// The camera being edited, or nil for the first one.
    var chosenCamera: UUID? { document.camera(activeCameraID) == nil ? nil : activeCameraID }

    func motion(of target: MotionTarget) -> Motion {
        switch target {
        case .camera(let id): return document.camera(id)?.motion ?? Motion()
        case .rig(let id): return document.rigIndex(id).map { document.rigs![$0].asMotion } ?? Motion()
        case .effect(let owner, let id): return document.effects(of: owner).first { $0.id == id }?.asMotion ?? Motion()
        case .layer(let id): return document.index(of: id).flatMap { document.layers[$0].motion } ?? Motion()
        case .group(let id): return document.group(id)?.motion ?? Motion()
        }
    }

    /// Pose at the playhead, without camera shake.
    var currentPose: Pose { motion(of: motionTarget).pose(at: Double(currentFrame)) }

    private func canMove(_ target: MotionTarget) -> Bool {
        var layer: UUID?, group: UUID?
        if case .layer(let id) = target { layer = id }
        if case .effect(.layer(let id), _) = target { layer = id }
        if case .group(let id) = target { group = id }
        if case .effect(.group(let id), _) = target { group = id }
        if let g = document.group(group), g.isLocked { show("“\(g.name)” is locked."); return false }
        if let layer, let i = document.index(of: layer), document.isLocked(document.layers[i]) {
            show("“\(document.layers[i].name)” is locked.")
            return false
        }
        return true
    }

    /// `live` changes show at once and wait for `endLiveEdit` to become an undo step.
    func editMotion(_ name: String, of target: MotionTarget, live: Bool = false, _ change: (inout Motion) -> Void) {
        guard canMove(target) else { return }
        func apply(_ doc: inout AnimDocument) {
            switch target {
            case .effect(let owner, let id):
                var list = doc.effects(of: owner)
                guard let i = list.firstIndex(where: { $0.id == id }) else { return }
                var m = list[i].asMotion
                change(&m)
                list[i].retime(m)
                doc.setEffects(list, of: owner)
            case .rig(let id):
                guard let i = doc.rigIndex(id) else { return }
                var m = doc.rigs![i].asMotion
                change(&m)
                doc.rigs![i].retime(m)
            case .camera(let id):
                doc.editCamera(id) { change(&$0.motion) }
            case .layer(let id):
                guard let i = doc.index(of: id) else { return }
                var m = doc.layers[i].motion ?? Motion()
                change(&m)
                doc.layers[i].motion = m == Motion() ? nil : m
            case .group(let id):
                doc.editGroup(id) {
                    var m = $0.motion ?? Motion()
                    change(&m)
                    $0.motion = m == Motion() ? nil : m
                }
            }
        }
        if live { editLive(apply) } else { edit(name, apply) }
    }

    /// Middle of the active drawing, where a move naturally turns and scales.
    func drawingCenter() -> CGPoint? {
        if let g = activeGroupID { return groupBox(g, anyFrame: true).map { CGPoint(x: $0.midX, y: $0.midY) } }
        guard let drawing = activeExposure?.drawing ?? activeLayer?.exposures.last?.drawing else { return nil }
        if isVector || centerCache?.drawing != drawing || centerCache?.revision != renderer.revision {
            centerCache = (drawing, renderer.revision, drawingBounds(drawing).map { CGPoint(x: $0.midX, y: $0.midY) })
        }
        return centerCache?.center
    }

    /// Where the current target turns and scales, before its movement is added.
    var restingPivot: CGPoint {
        let w = Double(document.width), h = Double(document.height)
        if case .camera = motionTarget { return CGPoint(x: w / 2, y: h / 2) }
        let m = motion(of: motionTarget)
        if m.isEmpty && m.pivotX == nil, let c = drawingCenter() { return c }
        let p = m.pivot(width: w, height: h)
        return CGPoint(x: p.x, y: p.y)
    }

    /// Changes the pose at the playhead, adding a key there if there isn't one.
    /// If the layer's last drawing ends before the playhead, it is held long enough to be seen.
    func setPose(live: Bool = true, _ change: (inout Pose) -> Void) {
        let target = motionTarget
        let frame = currentFrame
        guard canMove(target) else { return }
        if case .layer = target, activeLayer?.exposures.isEmpty ?? true { show("Draw something on this layer first."); return }
        if case .layer(let id) = target, let i = document.index(of: id), (document.layers[i].exposures.last?.end ?? 0) <= frame {
            editLive { $0.layers[i].holdLast(through: frame) }
        }
        if case .group(let id) = target {
            let kept = document.members(of: id), end = kept.compactMap { $0.exposures.last?.end }.max() ?? 0
            if end == 0 { show("Draw something in this group first."); return }
            // What was there until the end stays there.
            if end <= frame { editLive { d in for i in d.layers.indices where d.layers[i].group == id && d.layers[i].exposures.last?.end == end { d.layers[i].holdLast(through: frame) } } }
        }
        let pivot = restingPivot
        editMotion("Move", of: target, live: live) {
            if $0.isEmpty, !target.isCamera {
                $0.pivotX = pivot.x
                $0.pivotY = pivot.y
            }
            var pose = $0.pose(at: Double(frame))
            change(&pose)
            $0.set(pose, at: frame)
        }
    }

    func toggleKey() {
        let target = motionTarget
        if let key = motion(of: target).key(at: currentFrame) {
            editMotion("Delete Key", of: target) { $0.remove(key.id) }
        } else {
            setPose { _ in }
            endLiveEdit("Add Key")
        }
    }

    func jumpToKey(_ direction: Int) {
        stop()
        let frames = motion(of: motionTarget).keys.map(\.frame)
        if let f = direction > 0 ? frames.first(where: { $0 > currentFrame }) : frames.last(where: { $0 < currentFrame }) { go(to: f) }
    }

    /// Picks the row being animated, from a tap on its keys.
    func activate(_ target: MotionTarget) {
        switch target {
        case .camera(let id):
            editsCamera = true
            activeCameraID = id
        case .effect(let owner, _):
            stylesPicture = owner == .picture
            if case .layer(let id) = owner { activate(id) }
            if case .group(let id) = owner { activate(MotionTarget.group(id)) }
        case .rig(let id):
            editsCamera = false
            if activeRig?.id != id {
                if let g = document.allGroups.first(where: { $0.rig == id }) { activateGroup(g.id) } else if let l = document.layers.last(where: { $0.rig == id }) { activate(l.id) }
            }
            tool = .pose
        case .group(let id):
            editsCamera = false
            activateGroup(id)
        case .layer(let id):
            editsCamera = false
            activate(id)
        }
    }

    func addCamera(width: Int, height: Int) {
        edit("Add Camera") { $0.camera = Camera(width: width, height: height) }
        activeCameraID = nil
        editsCamera = true
        tool = .move
    }
    /// Another camera, starting from what the film shows right now.
    func addAnotherCamera() {
        guard let first = document.camera else { return }
        let taken = Set((document.moreCameras ?? []).map(\.name))
        let name = (2...).lazy.map { "Camera \($0)" }.first { !taken.contains($0) }!
        var made = Camera(width: first.width, height: first.height)
        if let pose = document.viewPose(at: Double(currentFrame)), pose != Pose() { made.motion.set(pose, at: currentFrame) }
        let extra = ExtraCamera(name: name, camera: made)
        edit("Add Camera") { $0.moreCameras = ($0.moreCameras ?? []) + [extra] }
        activeCameraID = extra.id
        editsCamera = true
        tool = .move
    }
    func removeCamera(_ id: UUID?) { edit("Remove Camera") { $0.removeCamera(id) } }
    func renameCamera(_ id: UUID, _ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        edit("Rename Camera") { if let i = $0.moreCameras?.firstIndex(where: { $0.id == id }) { $0.moreCameras![i].name = name } }
    }
    /// The film sees through this camera from the playhead on.
    func switchCamera(to id: UUID?) {
        stop()
        let frame = currentFrame
        edit("Switch Camera") { $0.cut(to: id, at: frame) }
    }
    func editCut(_ id: UUID, _ name: String, _ change: (inout CameraCut) -> Void) {
        edit(name) { if let i = $0.cameraCuts?.firstIndex(where: { $0.id == id }) { change(&$0.cameraCuts![i]) } }
    }
    func removeCut(_ id: UUID) {
        edit("Remove Switch") {
            $0.cameraCuts?.removeAll { $0.id == id }
            $0.cameraCuts = $0.usedCuts.isEmpty ? nil : $0.usedCuts
        }
    }
    func editCamera(_ name: String, live: Bool = false, _ change: (inout Camera) -> Void) {
        let id = chosenCamera
        if live { editLive { $0.editCamera(id, change) } } else { edit(name) { $0.editCamera(id, change) } }
    }

    // MARK: Layers

    func activate(_ layer: UUID) {
        if layer != activeLayerID { wantsMask = false }
        guard layer != activeLayerID || activeGroupID != nil else { return }
        finishSelection()
        finishPen()
        deselectShapes()
        let rig = activeRig?.id
        shapeDraft = nil
        activeLayerID = layer
        activeGroupID = nil
        if activeRig?.id != rig { selectedBone = nil; showsRest = false }
        if (tool.needsVector && !isVector) || (tool.needsRig && activeRig == nil) { tool = .brush }
        canvasChanged()
    }

    func addLayer(vector: Bool = false) {
        finishPen()
        deselectShapes()
        let at = (activeLayerIndex ?? document.layers.count - 1) + 1
        let used = Set(document.layers.map(\.name))
        let word = vector ? "Vector" : "Layer"
        let n = (1...).first { !used.contains("\(word) \($0)") }!
        var layer = AnimLayer(name: "\(word) \(n)")
        layer.kind = vector ? .vector : nil
        edit("Add Layer") { $0.layers.insert(layer, at: at) }
        activeLayerID = layer.id
        activeGroupID = nil
        selectedBone = nil
        showsRest = false
        if (tool.needsVector && !isVector) || (tool.needsRig && activeRig == nil) { tool = .brush }
        canvasChanged()
    }

    func duplicateLayer(_ id: UUID) {
        finishSelection()
        guard let i = document.index(of: id) else { return }
        var copy = document.layers[i]
        copy.id = UUID()
        copy.name += " copy"
        var ids: [UUID: UUID] = [:]
        for n in copy.exposures.indices {
            let old = copy.exposures[n].drawing
            // Linked cycles stay linked to each other inside the copy.
            let new = ids[old] ?? UUID()
            if ids[old] == nil {
                ids[old] = new
                if !copy.isVector { renderer.copyDrawing(from: old, to: new) }
            }
            copy.exposures[n].id = UUID()
            copy.exposures[n].drawing = new
        }
        if let marks = copy.carried { copy.carried = Dictionary(uniqueKeysWithValues: ids.compactMap { old, new in marks[old.uuidString].map { (new.uuidString, $0) } }) }
        if let mask = copy.mask {
            copy.mask?.drawing = UUID()
            renderer.copyDrawing(from: mask.drawing, to: copy.mask!.drawing)
        }
        edit("Duplicate Layer") {
            for (old, new) in ids { $0.vectors[new] = $0.vectors[old] }
            $0.layers.insert(copy, at: i + 1)
        }
        refreshThumbnails(Set(ids.values))
        activate(copy.id)
    }

    func deleteLayer(_ id: UUID) {
        guard document.layers.count > 1 else { show("A film needs at least one layer."); return }
        edit("Delete Layer") { $0.layers.removeAll { $0.id == id } }
    }

    /// Opening and closing is how the list looks, not a change to the film, so it isn't an undo step.
    func toggleOpen(_ id: UUID) {
        var next = document
        next.editGroup(id) { $0.isOpen.toggle() }
        smoothly { document = next }
    }

    /// Moves a layer up (+1) or down (-1) in the stack.
    func moveLayer(_ id: UUID, by delta: Int) {
        smoothly { edit("Move Layer") { $0.moveLayer(id, by: delta) } }
    }

    func editLayer(_ id: UUID, _ name: String, _ change: (inout AnimLayer) -> Void) {
        guard let i = document.index(of: id) else { return }
        edit(name) { change(&$0.layers[i]) }
    }

    func setOpacity(_ value: Double, of id: UUID) {
        guard let i = document.index(of: id) else { return }
        editLive { $0.layers[i].opacity = value }
    }

    func editActive(_ name: String, _ change: (inout AnimLayer) -> Void) { editLayer(activeLayerID, name, change) }

    // MARK: Brushes and swatches

    func addBrushCopy() {
        var b = brush
        b.id = UUID()
        b.name += " copy"
        brushes.append(b)
        brushID = b.id
    }

    func isPreset(_ b: Brush) -> Bool { b.id == eraser.id || Brush.presets.contains { $0.id == b.id } }

    func resetBrush() {
        if isErasing { eraser = Brush.eraser } else if let p = Brush.presets.first(where: { $0.id == brushID }) { brush = p }
    }

    func deleteBrush(_ id: UUID) {
        brushes.removeAll { $0.id == id }
        if brushID == id { brushID = brushes.first?.id ?? Brush.presets[0].id }
    }

    // MARK: Thumbnails and saving

    func refreshThumbnails(_ ids: Set<UUID>) {
        for id in ids { thumbnailVersions[id, default: 0] += 1 }
        let work = ids.map { ($0, renderer.tiles[$0] ?? [:], document.vectors[$0], thumbnailVersions[$0]!) }
        let (w, h, codec) = (document.width, document.height, renderer.codec)
        Task.detached(priority: .utility) { [weak self] in
            for (id, tiles, art, version) in work {
                let picture = art.map { VectorRaster.thumbnail($0, width: w, height: h, maxSide: 96) } ?? PixelImage.thumbnail(tiles, width: w, height: h, maxSide: 96, codec: codec)
                let image = picture.map { UIImage(cgImage: $0) }
                await self?.setThumbnail(image, id, version)
            }
        }
    }
    /// Thumbnails are drawn in the background, so a slow old one must not replace a newer one.
    private func setThumbnail(_ image: UIImage?, _ id: UUID, _ version: Int) {
        if thumbnailVersions[id] == version { thumbnails[id] = image }
    }

    /// Saves shortly after you stop working, so a crash loses seconds at most.
    private func scheduleSave() {
        document.modified = Date()
        saveState = .waiting
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled else { return }
            // Saving takes a moment, so never interrupt playback for it.
            if isPlaying { scheduleSave() } else { saveQuietly() }
        }
    }

    /// Files being written in the background.
    private final class PendingSave {
        let drawings: [UUID]
        let vectors: [UUID: VectorArt]
        var problem: Error?
        init(drawings: [UUID], vectors: [UUID: VectorArt]) { self.drawings = drawings; self.vectors = vectors }
    }

    /// Saves without holding up the pencil: only the picture for the gallery is drawn here.
    private func saveQuietly() {
        finishPendingSave()
        guard saveState != .saved else { return }
        saveState = .saving
        let changed = renderer.takeUnsaved(), vectors = document.vectors.filter { savedVectors[$0.key] != $0.value }
        let image = renderer.image(document, frame: document.activeRange.first)
        canvasChanged()
        let job = PendingSave(drawings: Array(changed.keys), vectors: vectors)
        pendingSave = job
        let doc = document, store = store, tag = renderer.codec.tag
        Self.writer.async { [weak self] in
            do { try store.save(doc, changed: changed, vectors: vectors, codecTag: tag, thumbnail: image.flatMap(Self.thumbnail)) } catch { job.problem = error }
            DispatchQueue.main.async { MainActor.assumeIsolated { if let self, self.pendingSave === job { self.finishPendingSave() } } }
        }
    }

    /// Waits for a background save, if there is one, and notes how it went.
    private func finishPendingSave() {
        guard let job = pendingSave else { return }
        Self.writer.sync {}
        pendingSave = nil
        if let problem = job.problem {
            renderer.markUnsaved(job.drawings)
            saveState = .failed
            show("Could not save: \(problem.localizedDescription)")
        } else {
            savedVectors.merge(job.vectors) { $1 }
            // Anything drawn since then is waiting for its own save.
            if saveState == .saving { saveState = .saved }
            onSave?()
        }
    }

    nonisolated private static func thumbnail(_ image: CGImage) -> Data? {
        let scale = min(1, 640 / CGFloat(max(image.width, image.height)))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).pngData { _ in UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size)) }
    }

    /// Saves before going on, for closing a film or changing scene.
    func saveNow() {
        saveTask?.cancel()
        saveQuietly()
        finishPendingSave()
    }
}

/// Small preferences kept between launches.
enum Settings {
    static func load<T: Decodable>(_ key: String) -> T? {
        UserDefaults.standard.data(forKey: "studio." + key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    static func save<T: Encodable>(_ value: T, _ key: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: "studio." + key)
    }

    static let starterSwatches = ["1C1F26", "FFFFFF", "C8452F", "E88A3C", "F2C94C", "5E8C4A", "2F7F79", "3A6EA5",
                                  "6B4E9B", "C7658B", "F1C9A5", "D49A6A", "8A5A3C", "4A3428", "8E969F", "CDD3D8"].compactMap { RGBA(hex: $0) }
}
