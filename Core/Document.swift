import Foundation

struct RGBA: Codable, Hashable {
    var r: Double
    var g: Double
    var b: Double
    var a: Double = 1

    static let black = RGBA(r: 0, g: 0, b: 0)
    static let white = RGBA(r: 1, g: 1, b: 1)

    /// Hue, saturation and brightness, each 0...1.
    var hsb: (h: Double, s: Double, b: Double) {
        let hi = max(r, g, b), lo = min(r, g, b), d = hi - lo
        guard d > 0 else { return (0, 0, hi) }
        var h: Double
        if hi == r { h = (g - b) / d } else if hi == g { h = 2 + (b - r) / d } else { h = 4 + (r - g) / d }
        h /= 6
        if h < 0 { h += 1 }
        return (h, d / hi, hi)
    }

    init(r: Double, g: Double, b: Double, a: Double = 1) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    init(h: Double, s: Double, b v: Double) {
        let x = (h - h.rounded(.down)) * 6
        let i = Int(x) % 6
        let f = x - x.rounded(.down)
        let p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
        switch i {
        case 0: self.init(r: v, g: t, b: p)
        case 1: self.init(r: q, g: v, b: p)
        case 2: self.init(r: p, g: v, b: t)
        case 3: self.init(r: p, g: q, b: v)
        case 4: self.init(r: t, g: p, b: v)
        default: self.init(r: v, g: p, b: q)
        }
    }

    init?(hex: String) {
        let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# \n"))
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(r: Double(v >> 16 & 255) / 255, g: Double(v >> 8 & 255) / 255, b: Double(v & 255) / 255)
    }

    var hex: String {
        func c(_ x: Double) -> Int { Int((min(max(x, 0), 1) * 255).rounded()) }
        return String(format: "%02X%02X%02X", c(r), c(g), c(b))
    }
}

/// Raw values are shared with the `blendPixel` switch in Shaders.metal.
enum BlendMode: Int, Codable, CaseIterable, Identifiable {
    case normal, multiply, screen, overlay, add, darken, lighten, softLight, hardLight, colorDodge, colorBurn, difference
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .normal: return "Normal"
        case .multiply: return "Multiply"
        case .screen: return "Screen"
        case .overlay: return "Overlay"
        case .add: return "Add"
        case .darken: return "Darken"
        case .lighten: return "Lighten"
        case .softLight: return "Soft Light"
        case .hardLight: return "Hard Light"
        case .colorDodge: return "Color Dodge"
        case .colorBurn: return "Color Burn"
        case .difference: return "Difference"
        }
    }
}

/// A drawing held on screen for `length` frames. Two exposures may show the
/// same drawing, which is how repeated cycles stay linked.
struct Exposure: Codable, Hashable, Identifiable {
    var id = UUID()
    var drawing: UUID
    var start: Int
    var length: Int
    /// Turns into the next drawing over this hold. Vector layers only.
    var morph: Ease?
    var end: Int { start + length }
    func contains(_ frame: Int) -> Bool { frame >= start && frame < end }
}

struct AnimLayer: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var opacity: Double = 1
    var isVisible = true
    var isLocked = false
    var alphaLock = false
    /// Shows only where the nearest unclipped layer below has paint.
    var isClipped = false
    var blend: BlendMode = .normal
    /// Index into the interface's label colors; 0 is no label.
    var label = 0
    /// Always sorted by start and never overlapping.
    var exposures: [Exposure] = []
    /// Optional so films saved before motion existed still open.
    var motion: Motion?
    var kind: Kind?
    /// Mouth chart: which drawing shows each `Mouth`, by raw value.
    var mouths: [String: UUID]?
    /// The rig that bends this layer, the bones allowed to move it, and hand-painted weights.
    var rig: UUID?
    var rigBones: [UUID]?
    var weights: [WeightDab]?
    var effects: [Effect]?
    var mask: LayerMask?
    /// Shown while working but left out of the finished film.
    var isGuide: Bool?
    /// The layer whose drawings these details belong to.
    var follows: UUID?
    /// Drawings made by Carry Forward, with a mark that tells if they were touched since.
    var carried: [String: Int]?
    /// The layer of lines this one holds the colors for.
    var colors: UUID?
    /// The group it is in.
    var group: UUID?

    enum Kind: String, Codable { case vector, video }
    var isVector: Bool { kind == .vector }
    /// Frames of a video, to draw over.
    var isVideo: Bool { kind == .video }
}

/// Hides part of a layer without erasing it. Paint in the mask's drawing is what's hidden.
struct LayerMask: Codable, Hashable {
    var drawing = UUID()
    var isOn = true
}

struct FrameRange: Codable, Hashable {
    var first: Int
    var last: Int
    var count: Int { last - first + 1 }
}

struct AnimDocument: Codable, Hashable, Identifiable {
    var formatVersion = 1
    var id = UUID()
    var name: String
    var width: Int
    var height: Int
    var fps: Int
    var background: RGBA = .white
    var transparentBackground = false
    /// Bottom layer first.
    var layers: [AnimLayer]
    var playbackRange: FrameRange?
    var camera: Camera?
    /// See Cameras.swift. All cameras share the first one's picture size.
    var moreCameras: [ExtraCamera]?
    var cameraCuts: [CameraCut]?
    var audio: [AudioTrack]?
    var rigs: [Rig]?
    /// Applied to the finished picture, after the camera.
    var pictureEffects: [Effect]?
    var perspective: PerspectiveGuide?
    /// Named colors that can be changed everywhere at once.
    var palette: [LinkedColor]?
    /// See Groups.swift.
    var groups: [LayerGroup]?
    /// When true the film is only as long as its drawings, however long the sound is.
    var ignoresAudioLength: Bool?
    var created = Date()
    var modified = Date()
    /// Artwork of vector drawings. Saved in its own files, so it is left out of `CodingKeys`.
    var vectors: [UUID: VectorArt] = [:]

    enum CodingKeys: String, CodingKey {
        case formatVersion, id, name, width, height, fps, background, transparentBackground, layers, playbackRange, camera, moreCameras, cameraCuts, audio, rigs, pictureEffects, perspective, palette, groups, ignoresAudioLength, created, modified
    }

    static let frameRates = [12, 15, 24, 25, 30, 48, 60]

    static func new(name: String, width: Int, height: Int, fps: Int) -> AnimDocument {
        var layer = AnimLayer(name: "Layer 1")
        layer.exposures = [Exposure(drawing: UUID(), start: 0, length: 2)]
        return AnimDocument(name: name, width: width, height: height, fps: fps, layers: [layer])
    }

    /// Long enough for the last drawing and the last key.
    var frameCount: Int {
        let drawings = layers.map { $0.exposures.last?.end ?? 0 }.max() ?? 0
        let keys = ((layers.map(\.motion) + allGroups.map(\.motion) + cameras.map { $0.camera.motion }).compactMap { $0?.keys.last?.frame } + usedRigs.compactMap { $0.keys.last?.frame } + animatedEffects.compactMap { $0.effect.keys.last?.frame }).max() ?? 0
        let sound = ignoresAudioLength == true ? 0 : audioTracks.flatMap(\.clips).map { $0.end(fps) }.max() ?? 0
        return max(1, drawings, keys + 1, sound)
    }

    /// The range that plays and exports, kept inside the film.
    var activeRange: FrameRange {
        let end = frameCount - 1
        guard let r = playbackRange else { return FrameRange(first: 0, last: end) }
        let first = min(max(r.first, 0), end)
        return FrameRange(first: first, last: min(max(r.last, first), end))
    }

    /// The scene as it appears in the finished film.
    var withoutGuides: AnimDocument {
        guard layers.contains(where: { $0.isGuide == true }) else { return self }
        var out = self
        out.layers.removeAll { $0.isGuide == true }
        return out
    }
    /// Length of the finished scene, however long a video being drawn over is.
    var filmFrames: Int { withoutGuides.frameCount }

    var audioTracks: [AudioTrack] { audio ?? [] }
    var audioFiles: Set<String> { Set(audioTracks.flatMap { $0.clips.map(\.file) }) }

    var drawingIDs: Set<UUID> { Set(layers.flatMap { $0.exposures.map(\.drawing) + Array(($0.mouths ?? [:]).values) + ($0.mask.map { [$0.drawing] } ?? []) }) }

    func index(of layer: UUID) -> Int? { layers.firstIndex { $0.id == layer } }

    /// The layer a clipped layer is masked by, or nil if there is none below it.
    func clipBase(of index: Int) -> Int? {
        guard layers.indices.contains(index), layers[index].isClipped else { return nil }
        guard let base = layers[..<index].lastIndex(where: { !$0.isClipped }) else { return nil }
        // A group only clips to what's in it.
        return layers[base].group == layers[index].group ? base : nil
    }
}
