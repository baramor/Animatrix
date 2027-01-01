import Foundation

/// One adjustable value of an effect.
struct EffectSetting: Hashable, Identifiable {
    enum Unit { case percent, pixels, degrees, frames, signedPercent, plain, stops }
    var id: String
    var title: String
    var range: ClosedRange<Double>
    var start: Double
    var unit: Unit = .percent
    /// Spreads out the low end of the slider.
    var curved = false

    func text(_ v: Double) -> String {
        switch unit {
        case .percent: return "\(Int((v * 100).rounded()))%"
        case .signedPercent: return (v > 0.004 ? "+" : "") + "\(Int((v * 100).rounded()))%"
        case .pixels: return String(format: v < 10 ? "%.1f px" : "%.0f px", v)
        case .degrees: return "\(Int(v.rounded()))°"
        case .frames: return Int(v.rounded()) == 1 ? "every frame" : "every \(Int(v.rounded())) frames"
        case .plain: return String(format: "%.2f", v)
        case .stops: return String(format: "%+.1f", v)
        }
    }
}

struct EffectKey: Codable, Hashable, Identifiable {
    var id = UUID()
    var frame: Int
    var values: [String: Double]
    var colors: [RGBA]
    var ease = Ease.easeInOut
}

/// A change to how a layer or the whole picture looks. The artwork itself is never altered.
struct Effect: Codable, Hashable, Identifiable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case blur, motionBlur, glow, bloom, shadow, outline
        case color, hue, levels, curves, gradientMap
        case grain, noise, vignette, aberration
        case wave, wobble, removeColor
        var id: String { rawValue }
    }

    var id = UUID()
    var kind: Kind
    var isOn = true
    var values: [String: Double] = [:]
    var colors: [RGBA] = []
    /// Sorted by frame. When there are any, they replace `values` and `colors`.
    var keys: [EffectKey] = []

    init(_ kind: Kind, _ values: [String: Double] = [:], colors: [RGBA]? = nil) {
        self.kind = kind
        self.values = values
        self.colors = colors ?? kind.startColors
    }

    func at(_ frame: Double) -> Resolved {
        guard let first = keys.first, let last = keys.last else { return Resolved(kind: kind, values: values, colors: colors) }
        if frame <= Double(first.frame) { return Resolved(kind: kind, values: first.values, colors: first.colors) }
        if frame >= Double(last.frame) { return Resolved(kind: kind, values: last.values, colors: last.colors) }
        let i = keys.lastIndex { Double($0.frame) <= frame }!, a = keys[i], b = keys[i + 1]
        let t = a.ease.value((frame - Double(a.frame)) / Double(b.frame - a.frame))
        var out: [String: Double] = [:]
        for s in kind.settings {
            let p = a.values[s.id] ?? s.start, q = b.values[s.id] ?? s.start
            // Overshooting is fine, but never past what the effect can draw.
            out[s.id] = min(max(p + (q - p) * t, s.range.lowerBound), s.range.upperBound)
        }
        let k = min(max(t, 0), 1)
        let colors = a.colors.enumerated().map { i, c -> RGBA in
            guard i < b.colors.count else { return c }
            let d = b.colors[i]
            return RGBA(r: c.r + (d.r - c.r) * k, g: c.g + (d.g - c.g) * k, b: c.b + (d.b - c.b) * k, a: c.a + (d.a - c.a) * k)
        }
        return Resolved(kind: kind, values: out, colors: colors)
    }

    /// Changes the look at a frame: at a key when the effect is animated, everywhere when it isn't.
    mutating func set(at frame: Int, _ change: (inout [String: Double], inout [RGBA]) -> Void) {
        guard !keys.isEmpty else { change(&values, &colors); return }
        var now = at(Double(frame))
        change(&now.values, &now.colors)
        setKey(at: frame, now)
    }

    mutating func setKey(at frame: Int, _ look: Resolved) {
        if let i = keys.firstIndex(where: { $0.frame == frame }) {
            keys[i].values = look.values
            keys[i].colors = look.colors
        } else {
            keys.insert(EffectKey(frame: max(0, frame), values: look.values, colors: look.colors), at: keys.firstIndex { $0.frame > frame } ?? keys.count)
        }
    }

    mutating func toggleKey(at frame: Int) {
        if let i = keys.firstIndex(where: { $0.frame == frame }) {
            // Keep the last look when the effect stops being animated.
            if keys.count == 1 { values = keys[i].values; colors = keys[i].colors }
            keys.remove(at: i)
        } else { setKey(at: frame, at(Double(frame))) }
    }

    /// Settings at one moment.
    struct Resolved: Hashable {
        var kind: Kind
        var values: [String: Double]
        var colors: [RGBA]

        subscript(_ id: String) -> Double { values[id] ?? kind.setting(id)?.start ?? 0 }
        func color(_ i: Int) -> RGBA { i < colors.count ? colors[i] : (i < kind.startColors.count ? kind.startColors[i] : .black) }

        /// True when the effect would leave the picture exactly as it is, so it can be skipped.
        var doesNothing: Bool {
            switch kind {
            case .blur: return self["size"] < 0.05
            case .motionBlur: return self["length"] < 0.5 && self["follow"] <= 0
            case .glow, .bloom: return self["strength"] <= 0
            case .shadow: return self["opacity"] <= 0
            case .outline: return self["width"] < 0.05
            case .color: return ["exposure", "contrast", "warmth", "tint"].allSatisfy { abs(self[$0]) < 0.001 }
            case .hue: return abs(self["hue"]) < 0.01 && abs(self["saturation"] - 1) < 0.001 && abs(self["lightness"]) < 0.001
            case .levels, .curves: return curveTable() == Self.straight
            case .gradientMap, .grain, .noise, .vignette, .wave, .wobble, .aberration: return self["amount"] <= 0
            case .removeColor: return false
            }
        }

        private static let straight: [Float] = (0..<1024).map { Float($0 / 4) / 255 }

        /// 256 steps of red, green, blue and an unused fourth value, for levels and curves.
        func curveTable() -> [Float] {
            var out = [Float](repeating: 0, count: 1024)
            switch kind {
            case .levels:
                let lo = self["black"], hi = max(lo + 0.004, self["white"]), g = 1 / max(0.05, self["middle"]), a = self["outBlack"], b = self["outWhite"]
                for i in 0..<256 {
                    let x = min(max((Double(i) / 255 - lo) / (hi - lo), 0), 1)
                    for c in 0..<4 { out[i * 4 + c] = Float(a + (b - a) * (g == 1 ? x : pow(x, g))) }
                }
            case .curves:
                let all = Curve(self, "m"), each = ["r", "g", "b"].map { Curve(self, $0) }
                for i in 0..<256 {
                    let x = all.value(Double(i) / 255)
                    for c in 0..<3 { out[i * 4 + c] = Float(each[c].value(x)) }
                    out[i * 4 + 3] = Float(x)
                }
            default: return Self.straight
            }
            return out
        }
    }

    /// A smooth line through five evenly spaced points that never overshoots them.
    struct Curve {
        let y: [Double]
        private let slope: [Double]

        init(_ look: Resolved, _ channel: String) { self.init((0..<5).map { look["\(channel)\($0)"] }) }
        init(_ points: [Double]) {
            y = points
            let d = zip(points, points.dropFirst()).map { ($1 - $0) * 4 }
            var m: [Double] = [d[0]]
            for (a, b) in zip(d, d.dropFirst()) { m.append(a * b <= 0 ? 0 : 2 * a * b / (a + b)) }
            m.append(d[d.count - 1])
            for i in d.indices where d[i] == 0 { m[i] = 0; m[i + 1] = 0 }
            slope = m
        }
        func value(_ x: Double) -> Double {
            let p = min(max(x, 0), 1) * 4, i = min(3, Int(p)), t = p - Double(i), t2 = t * t, t3 = t2 * t
            let from: Double = (2 * t3 - 3 * t2 + 1) * y[i] + (t3 - 2 * t2 + t) * slope[i] / 4
            let to: Double = (3 * t2 - 2 * t3) * y[i + 1] + (t3 - t2) * slope[i + 1] / 4
            let v = from + to
            return min(max(v, 0), 1)
        }
    }
}

extension Effect.Kind {
    typealias S = EffectSetting

    var title: String {
        switch self {
        case .blur: return "Blur"
        case .motionBlur: return "Motion Blur"
        case .glow: return "Glow"
        case .bloom: return "Bloom"
        case .shadow: return "Drop Shadow"
        case .outline: return "Outline"
        case .color: return "Color Correction"
        case .hue: return "Hue and Saturation"
        case .levels: return "Levels"
        case .curves: return "Curves"
        case .gradientMap: return "Gradient Map"
        case .grain: return "Film Grain"
        case .noise: return "Noise"
        case .vignette: return "Vignette"
        case .aberration: return "Color Fringing"
        case .wave: return "Wave"
        case .wobble: return "Wobble"
        case .removeColor: return "Remove a Color"
        }
    }

    var symbol: String {
        switch self {
        case .blur: return "drop.halffull"
        case .motionBlur: return "wind"
        case .glow: return "sun.max"
        case .bloom: return "sparkles"
        case .shadow: return "square.filled.on.square"
        case .outline: return "circle"
        case .color: return "thermometer.medium"
        case .hue: return "paintpalette"
        case .levels: return "chart.bar"
        case .curves: return "point.topleft.down.to.point.bottomright.curvepath"
        case .gradientMap: return "square.split.1x2"
        case .grain: return "film"
        case .noise: return "aqi.medium"
        case .vignette: return "circle.dashed"
        case .aberration: return "circle.grid.cross"
        case .wave: return "water.waves"
        case .wobble: return "scribble"
        case .removeColor: return "eyedropper"
        }
    }

    /// These need the empty space around artwork, so they make no sense on a finished picture.
    var isForLayersOnly: Bool { [.shadow, .outline, .glow, .removeColor].contains(self) }

    static let groups: [(name: String, kinds: [Effect.Kind])] = [
        ("Light and Edges", [.glow, .bloom, .shadow, .outline]), ("Blur", [.blur, .motionBlur]),
        ("Color", [.color, .hue, .levels, .curves, .gradientMap, .removeColor]),
        ("Texture", [.grain, .noise, .vignette, .aberration]), ("Distort", [.wave, .wobble]),
    ]

    var startColors: [RGBA] {
        switch self {
        case .glow: return [RGBA(r: 1, g: 0.85, b: 0.5)]
        case .shadow, .outline: return [RGBA(r: 0.05, g: 0.06, b: 0.1)]
        case .gradientMap: return [RGBA(r: 0.10, g: 0.09, b: 0.25), RGBA(r: 0.78, g: 0.34, b: 0.36), RGBA(r: 1, g: 0.90, b: 0.68)]
        case .removeColor: return [.white]
        default: return []
        }
    }
    var colorTitles: [String] {
        switch self {
        case .gradientMap: return ["Shadows", "Middle", "Highlights"]
        case .removeColor: return ["Color to remove"]
        default: return startColors.isEmpty ? [] : ["Color"]
        }
    }

    func setting(_ id: String) -> EffectSetting? { settings.first { $0.id == id } }

    var settings: [EffectSetting] {
        switch self {
        case .blur: return [S(id: "size", title: "Size", range: 0...150, start: 10, unit: .pixels, curved: true)]
        case .motionBlur: return [S(id: "follow", title: "From its own movement", range: 0...3, start: 1), S(id: "length", title: "Extra length", range: 0...300, start: 0, unit: .pixels, curved: true),
                                  S(id: "angle", title: "Angle", range: -90...90, start: 0, unit: .degrees)]
        case .glow: return [S(id: "size", title: "Size", range: 1...200, start: 30, unit: .pixels, curved: true), S(id: "strength", title: "Strength", range: 0...3, start: 1)]
        case .bloom: return [S(id: "strength", title: "Strength", range: 0...3, start: 0.8), S(id: "size", title: "Size", range: 1...200, start: 40, unit: .pixels, curved: true),
                             S(id: "threshold", title: "Only brighter than", range: 0...1, start: 0.65)]
        case .shadow: return [S(id: "distance", title: "Distance", range: 0...300, start: 18, unit: .pixels, curved: true), S(id: "angle", title: "Angle", range: -180...180, start: 45, unit: .degrees),
                              S(id: "size", title: "Softness", range: 0...150, start: 12, unit: .pixels, curved: true), S(id: "opacity", title: "Opacity", range: 0...1, start: 0.5)]
        case .outline: return [S(id: "width", title: "Width", range: 0...60, start: 6, unit: .pixels, curved: true)]
        case .color: return [S(id: "exposure", title: "Exposure", range: -3...3, start: 0, unit: .stops), S(id: "contrast", title: "Contrast", range: -1...1, start: 0, unit: .signedPercent),
                             S(id: "warmth", title: "Cool to warm", range: -1...1, start: 0, unit: .signedPercent), S(id: "tint", title: "Green to pink", range: -1...1, start: 0, unit: .signedPercent)]
        case .hue: return [S(id: "hue", title: "Hue", range: -180...180, start: 0, unit: .degrees), S(id: "saturation", title: "Saturation", range: 0...2, start: 1),
                           S(id: "lightness", title: "Lightness", range: -1...1, start: 0, unit: .signedPercent)]
        case .levels: return [S(id: "black", title: "Black point", range: 0...0.95, start: 0), S(id: "middle", title: "Midtones", range: 0.2...4, start: 1, unit: .plain, curved: true),
                              S(id: "white", title: "White point", range: 0.05...1, start: 1), S(id: "outBlack", title: "Darkest becomes", range: 0...1, start: 0), S(id: "outWhite", title: "Lightest becomes", range: 0...1, start: 1)]
        case .curves: return ["m", "r", "g", "b"].flatMap { c in (0..<5).map { S(id: "\(c)\($0)", title: "", range: 0...1, start: Double($0) / 4) } }
        case .gradientMap: return [S(id: "amount", title: "Amount", range: 0...1, start: 1)]
        case .grain: return [S(id: "amount", title: "Amount", range: 0...1, start: 0.3), S(id: "size", title: "Size", range: 1...8, start: 2, unit: .pixels), S(id: "hold", title: "Changes", range: 1...6, start: 1, unit: .frames)]
        case .noise: return [S(id: "amount", title: "Amount", range: 0...1, start: 0.25), S(id: "size", title: "Size", range: 1...16, start: 1, unit: .pixels), S(id: "color", title: "Color", range: 0...1, start: 0),
                             S(id: "hold", title: "Changes", range: 1...6, start: 1, unit: .frames)]
        case .vignette: return [S(id: "amount", title: "Amount", range: 0...1, start: 0.5), S(id: "size", title: "Clear area", range: 0...1.2, start: 0.55)]
        case .aberration: return [S(id: "amount", title: "Amount", range: 0...60, start: 6, unit: .pixels, curved: true)]
        case .wave: return [S(id: "amount", title: "Height", range: 0...150, start: 14, unit: .pixels, curved: true), S(id: "length", title: "Length", range: 10...800, start: 160, unit: .pixels, curved: true),
                            S(id: "speed", title: "Waves a second", range: -4...4, start: 1, unit: .plain), S(id: "angle", title: "Direction", range: -90...90, start: 0, unit: .degrees)]
        case .wobble: return [S(id: "amount", title: "Amount", range: 0...80, start: 4, unit: .pixels, curved: true), S(id: "size", title: "Size", range: 5...400, start: 45, unit: .pixels, curved: true),
                              S(id: "hold", title: "Changes", range: 1...12, start: 3, unit: .frames)]
        case .removeColor: return [S(id: "tolerance", title: "How close", range: 0...1, start: 0.12), S(id: "soft", title: "Soft edge", range: 0...0.5, start: 0.08)]
        }
    }
}

/// Stacks of effects that make a look in one tap.
enum EffectLooks {
    static let picture: [(name: String, effects: [Effect])] = [
        ("Old Film", [Effect(.hue, ["saturation": 0.0]), Effect(.gradientMap, ["amount": 0.75], colors: [RGBA(r: 0.11, g: 0.07, b: 0.05), RGBA(r: 0.62, g: 0.47, b: 0.32), RGBA(r: 1, g: 0.95, b: 0.82)]),
                      Effect(.wobble, ["amount": 1.5, "size": 380, "hold": 2]), Effect(.grain, ["amount": 0.45, "size": 2.5]), Effect(.vignette, ["amount": 0.7, "size": 0.45])]),
        ("Dream", [Effect(.bloom, ["strength": 1.1, "size": 70, "threshold": 0.5]), Effect(.color, ["exposure": 0.15, "contrast": -0.12, "warmth": 0.18])]),
        ("Night", [Effect(.color, ["exposure": -1.1, "contrast": 0.12, "warmth": -0.65]), Effect(.hue, ["saturation": 0.7]), Effect(.vignette, ["amount": 0.6])]),
        ("Old TV", [Effect(.aberration, ["amount": 7]), Effect(.wave, ["amount": 2.5, "length": 90, "speed": 1.5, "angle": 90]), Effect(.noise, ["amount": 0.2, "size": 2, "color": 0.6]), Effect(.color, ["contrast": 0.15])]),
        ("Sunset", [Effect(.gradientMap, ["amount": 0.45]), Effect(.bloom, ["strength": 0.6]), Effect(.color, ["warmth": 0.3])]),
        ("Comic Ink", [Effect(.levels, ["black": 0.12, "white": 0.88]), Effect(.hue, ["saturation": 1.45])]),
    ]
    static let layer: [(name: String, effects: [Effect])] = [
        ("Boiling Lines", [Effect(.wobble)]),
        ("Neon", [Effect(.glow, ["size": 45, "strength": 2], colors: [RGBA(r: 0.25, g: 0.85, b: 1)])]),
        ("Sticker", [Effect(.outline, ["width": 10], colors: [.white]), Effect(.shadow, ["distance": 8, "size": 9, "opacity": 0.45])]),
        ("Ghost", [Effect(.hue, ["saturation": 0.25, "lightness": 0.25]), Effect(.blur, ["size": 2]), Effect(.glow, ["size": 35, "strength": 0.9], colors: [RGBA(r: 0.7, g: 0.9, b: 1)]), Effect(.wave, ["amount": 5, "length": 220, "speed": 0.6])]),
        ("Out of Focus", [Effect(.blur, ["size": 16])]),
        ("Underwater", [Effect(.wave, ["amount": 7, "length": 180, "speed": 0.5]), Effect(.color, ["warmth": -0.5, "exposure": -0.2])]),
    ]
}

/// A stack kept for use in other films.
struct SavedEffects: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var effects: [Effect]
}

extension Array where Element == Effect {
    /// The same effects as separate copies, so changing one stack never changes another.
    var copied: [Effect] {
        map { e in
            var e = e
            e.id = UUID()
            for i in e.keys.indices { e.keys[i].id = UUID() }
            return e
        }
    }
}

/// What a stack of effects is applied to.
enum EffectOwner: Hashable {
    case layer(UUID)
    case group(UUID)
    case picture
}

extension AnimDocument {
    func effects(of owner: EffectOwner) -> [Effect] {
        switch owner {
        case .picture: return pictureEffects ?? []
        case .layer(let id): return index(of: id).flatMap { layers[$0].effects } ?? []
        case .group(let id): return group(id)?.effects ?? []
        }
    }
    mutating func setEffects(_ list: [Effect], of owner: EffectOwner) {
        switch owner {
        case .picture: pictureEffects = list.isEmpty ? nil : list
        case .layer(let id): if let i = index(of: id) { layers[i].effects = list.isEmpty ? nil : list }
        case .group(let id): editGroup(id) { $0.effects = list.isEmpty ? nil : list }
        }
    }
    /// Every effect with keys, picture first and then layers from the top.
    var animatedEffects: [(owner: EffectOwner, effect: Effect)] {
        (pictureEffects ?? []).filter { !$0.keys.isEmpty }.map { (owner: .picture, effect: $0) }
            + allGroups.flatMap { g in (g.effects ?? []).filter { !$0.keys.isEmpty }.map { (owner: .group(g.id), effect: $0) } }
            + layers.reversed().flatMap { l in (l.effects ?? []).filter { !$0.keys.isEmpty }.map { (owner: .layer(l.id), effect: $0) } }
    }

    /// How far a layer travels during one frame, for blur that follows movement.
    func travel(_ layer: AnimLayer, at frame: Double) -> (x: Double, y: Double) {
        let m = layer.motion ?? Motion()
        guard m.keys.count > 1 || (group(of: layer)?.motion?.keys.count ?? 0) > 1 else { return (0, 0) }
        let p = m.pivot(width: Double(width), height: Double(height))
        let a = layerMatrix(layer, at: frame - 0.5).apply(p.x, p.y), b = layerMatrix(layer, at: frame + 0.5).apply(p.x, p.y)
        return (b.x - a.x, b.y - a.y)
    }
    func travel(group g: LayerGroup, at frame: Double) -> (x: Double, y: Double) {
        guard let m = g.motion, m.keys.count > 1 else { return (0, 0) }
        let p = m.pivot(width: Double(width), height: Double(height))
        let a = groupMatrix(g.id, at: frame - 0.5).apply(p.x, p.y), b = groupMatrix(g.id, at: frame + 0.5).apply(p.x, p.y)
        return (b.x - a.x, b.y - a.y)
    }
    /// How far the view slides during one frame, in finished-picture pixels.
    func cameraTravel(at frame: Double) -> (x: Double, y: Double) {
        guard let c = camera else { return (0, 0) }
        // Compared through the same camera, so a cut doesn't count as movement.
        let held = Int(frame.rounded(.down))
        func middle(_ f: Double) -> (x: Double, y: Double)? {
            guard let now = viewMatrix(at: frame, held: held), let then = viewMatrix(at: f, held: held)?.apply(Double(c.width) / 2, Double(c.height) / 2) else { return nil }
            return now.inverted?.apply(then.x, then.y)
        }
        guard let a = middle(frame - 0.5), let b = middle(frame + 0.5) else { return (0, 0) }
        return (a.x - b.x, a.y - b.y)
    }
}
