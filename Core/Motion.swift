import Foundation

/// A 2D transform with the same meaning as CGAffineTransform, usable without Apple frameworks.
struct Affine: Equatable {
    var a = 1.0, b = 0.0, c = 0.0, d = 1.0, tx = 0.0, ty = 0.0
    /// This one first, then the other.
    func then(_ m: Affine) -> Affine {
        if m == Affine() { return self }
        return Affine(a: a * m.a + b * m.c, b: a * m.b + b * m.d, c: c * m.a + d * m.c, d: c * m.b + d * m.d, tx: tx * m.a + ty * m.c + m.tx, ty: tx * m.b + ty * m.d + m.ty)
    }
    func apply(_ x: Double, _ y: Double) -> (x: Double, y: Double) { (a * x + c * y + tx, b * x + d * y + ty) }
}

/// Where a layer or camera is at one moment. Position is an offset in canvas pixels.
struct Pose: Codable, Hashable {
    var x = 0.0
    var y = 0.0
    var scaleX = 1.0
    var scaleY = 1.0
    /// Degrees, clockwise on screen. May pass 360 for several turns.
    var rotation = 0.0
    var opacity = 1.0

    /// Scales and turns around the pivot, then moves.
    func matrix(pivotX: Double, pivotY: Double) -> Affine {
        let r = rotation * .pi / 180
        let a = cos(r) * scaleX, b = sin(r) * scaleX, c = -sin(r) * scaleY, d = cos(r) * scaleY
        return Affine(a: a, b: b, c: c, d: d,
                      tx: pivotX + x - (a * pivotX + c * pivotY), ty: pivotY + y - (b * pivotX + d * pivotY))
    }
}

enum Channel: Int, CaseIterable, Identifiable {
    case x, y, scaleX, scaleY, rotation, opacity
    var id: Int { rawValue }
    var title: String { ["Across", "Down", "Width", "Height", "Rotation", "Opacity"][rawValue] }
    var path: WritableKeyPath<Pose, Double> {
        [\Pose.x, \Pose.y, \Pose.scaleX, \Pose.scaleY, \Pose.rotation, \Pose.opacity][rawValue]
    }
    /// Keeps values the renderer can use: a scale of exactly zero has no inverse.
    func clamp(_ v: Double) -> Double {
        switch self {
        case .scaleX, .scaleY: return min(max(v, 0.01), 20)
        case .opacity: return min(max(v, 0), 1)
        case .x, .y: return min(max(v, -20_000), 20_000)
        case .rotation: return min(max(v, -36_000), 36_000)
        }
    }
}

/// How movement is spread between one key and the next.
struct Ease: Codable, Hashable {
    enum Kind: Int, Codable { case curve, hold, bounce, elastic }
    var kind = Kind.curve
    var x1 = 0.0, y1 = 0.0, x2 = 1.0, y2 = 1.0

    static let linear = Ease()
    static let easeIn = Ease(x1: 0.42, y1: 0, x2: 1, y2: 1)
    static let easeOut = Ease(x1: 0, y1: 0, x2: 0.58, y2: 1)
    static let easeInOut = Ease(x1: 0.42, y1: 0, x2: 0.58, y2: 1)
    static let anticipate = Ease(x1: 0.36, y1: -0.5, x2: 0.7, y2: 1)
    static let overshoot = Ease(x1: 0.3, y1: 0, x2: 0.5, y2: 1.55)

    static let presets: [(name: String, ease: Ease)] = [
        ("Linear", .linear), ("Slow in", .easeIn), ("Slow out", .easeOut), ("Slow in and out", .easeInOut),
        ("Anticipate", .anticipate), ("Overshoot", .overshoot),
        ("Bounce", Ease(kind: .bounce)), ("Elastic", Ease(kind: .elastic)), ("Hold", Ease(kind: .hold)),
    ]
    var name: String { Self.presets.first { $0.ease == self }?.name ?? "Custom" }

    /// Maps progress through time (0...1) to progress through the move. May pass 1 for overshoot.
    func value(_ t: Double) -> Double {
        if t <= 0 { return 0 }
        if t >= 1 { return 1 }
        switch kind {
        case .hold: return 0
        case .bounce:
            let n = 7.5625, d = 2.75
            if t < 1 / d { return n * t * t }
            if t < 2 / d { let u = t - 1.5 / d; return n * u * u + 0.75 }
            if t < 2.5 / d { let u = t - 2.25 / d; return n * u * u + 0.9375 }
            let u = t - 2.625 / d
            return n * u * u + 0.984375
        case .elastic: return pow(2, -10 * t) * sin((t * 10 - 0.75) * 2 * .pi / 3) + 1
        case .curve:
            func bezier(_ p1: Double, _ p2: Double, _ s: Double) -> Double {
                let r = 1 - s
                return 3 * r * r * s * p1 + 3 * r * s * s * p2 + s * s * s
            }
            // x is increasing in s, so bisection always lands on the answer.
            let cx1 = min(max(x1, 0), 1), cx2 = min(max(x2, 0), 1)
            var lo = 0.0, hi = 1.0
            for _ in 0..<40 {
                let mid = (lo + hi) / 2
                if bezier(cx1, cx2, mid) < t { lo = mid } else { hi = mid }
            }
            return bezier(y1, y2, (lo + hi) / 2)
        }
    }
}

struct Keyframe: Codable, Hashable, Identifiable {
    var id = UUID()
    var frame: Int
    var pose: Pose
    /// Shapes the move from this key to the next one.
    var ease = Ease.easeInOut
}

/// Keyed movement for a layer or the camera.
struct Motion: Codable, Hashable {
    /// Always sorted, never two on one frame.
    var keys: [Keyframe] = []
    /// Bends the path into smooth arcs through the keys instead of straight lines.
    var isCurved = false
    /// Nil means the middle of the canvas.
    var pivotX: Double?
    var pivotY: Double?

    var isEmpty: Bool { keys.isEmpty }

    func key(at frame: Int) -> Keyframe? { keys.first { $0.frame == frame } }

    /// The key whose easing covers `frame`: the last one at or before it.
    func segmentStart(at frame: Int) -> Keyframe? { keys.last { $0.frame <= frame } }

    func pose(at frame: Double) -> Pose {
        guard let first = keys.first, let last = keys.last else { return Pose() }
        if frame <= Double(first.frame) { return first.pose }
        if frame >= Double(last.frame) { return last.pose }
        let i = keys.lastIndex { Double($0.frame) <= frame }!
        let from = keys[i], to = keys[i + 1]
        let t = from.ease.value((frame - Double(from.frame)) / Double(to.frame - from.frame))
        var out = Pose()
        for c in Channel.allCases {
            let a = from.pose[keyPath: c.path], b = to.pose[keyPath: c.path]
            var v = a + (b - a) * t
            if isCurved, c == .x || c == .y {
                let before = i > 0 ? keys[i - 1].pose[keyPath: c.path] : a
                let after = i + 2 < keys.count ? keys[i + 2].pose[keyPath: c.path] : b
                v = Self.throughPoints(before, a, b, after, t)
            }
            out[keyPath: c.path] = c.clamp(v)
        }
        return out
    }

    /// Catmull-Rom. Outside 0...1 it carries on straight, so overshoot stays controlled.
    private static func throughPoints(_ p0: Double, _ p1: Double, _ p2: Double, _ p3: Double, _ t: Double) -> Double {
        let m1 = (p2 - p0) / 2, m2 = (p3 - p1) / 2
        if t < 0 { return p1 + m1 * t }
        if t > 1 { return p2 + m2 * (t - 1) }
        let t2 = t * t, t3 = t2 * t
        return (2 * t3 - 3 * t2 + 1) * p1 + (t3 - 2 * t2 + t) * m1 + (3 * t2 - 2 * t3) * p2 + (t3 - t2) * m2
    }

    /// Adds a key, or changes the one already there.
    mutating func set(_ pose: Pose, at frame: Int) {
        var pose = pose
        for c in Channel.allCases { pose[keyPath: c.path] = c.clamp(pose[keyPath: c.path]) }
        if let i = keys.firstIndex(where: { $0.frame == frame }) {
            keys[i].pose = pose
        } else {
            let at = keys.firstIndex { $0.frame > frame } ?? keys.count
            keys.insert(Keyframe(frame: max(0, frame), pose: pose), at: at)
        }
    }

    mutating func remove(_ id: UUID) { keys.removeAll { $0.id == id } }

    /// Retimes a key. Does nothing if another key is already on that frame.
    mutating func move(_ id: UUID, to frame: Int) {
        let frame = max(0, frame)
        guard key(at: frame) == nil, let i = keys.firstIndex(where: { $0.id == id }) else { return }
        keys[i].frame = frame
        keys.sort { $0.frame < $1.frame }
    }

    func pivot(width: Double, height: Double) -> (x: Double, y: Double) { (pivotX ?? width / 2, pivotY ?? height / 2) }

    /// Moves the pivot and corrects every key, so nothing jumps on any keyed frame.
    mutating func setPivot(x: Double, y: Double, width: Double, height: Double) {
        let old = pivot(width: width, height: height)
        let dx = x - old.x, dy = y - old.y
        for i in keys.indices {
            let m = keys[i].pose.matrix(pivotX: 0, pivotY: 0)
            keys[i].pose.x += m.a * dx + m.c * dy - dx
            keys[i].pose.y += m.b * dx + m.d * dy - dy
        }
        pivotX = x
        pivotY = y
    }

    func matrix(at frame: Double, width: Double, height: Double) -> Affine {
        let p = pivot(width: width, height: height)
        return pose(at: frame).matrix(pivotX: p.x, pivotY: p.y)
    }
}

/// The finished picture is whatever this frame sees.
struct Camera: Codable, Hashable {
    var motion = Motion()
    /// Size of the finished picture in pixels.
    var width: Int
    var height: Int
    /// Handheld shake in canvas pixels.
    var shake = 0.0
    /// Roughly how many shakes a second.
    var shakeSpeed = 6.0

    /// Position with shake included. The same frame always shakes the same way.
    func pose(at frame: Double, fps: Int) -> Pose {
        var p = motion.pose(at: frame)
        guard shake > 0 else { return p }
        let t = frame / Double(max(1, fps)) * shakeSpeed
        p.x += Self.wander(t, 11) * shake
        p.y += Self.wander(t, 47) * shake
        p.rotation += Self.wander(t, 83) * shake * 0.03
        return p
    }

    private static func wander(_ t: Double, _ seed: UInt64) -> Double {
        func point(_ i: Int) -> Double {
            var rng = SplitMix64(state: UInt64(bitPattern: Int64(i)) &* 7919 &+ seed)
            return rng.signed()
        }
        let i = Int(t.rounded(.down)), f = t - t.rounded(.down)
        let s = f * f * (3 - 2 * f)
        return point(i) * (1 - s) + point(i + 1) * s
    }

    /// Maps the finished picture's pixels to canvas pixels. `scaleX` is the zoom.
    func matrix(at frame: Double, fps: Int, canvasWidth: Double, canvasHeight: Double) -> Affine {
        matrix(for: pose(at: frame, fps: fps), canvasWidth: canvasWidth, canvasHeight: canvasHeight)
    }
    func matrix(for p: Pose, canvasWidth: Double, canvasHeight: Double) -> Affine {
        let r = p.rotation * .pi / 180, s = 1 / max(0.01, p.scaleX)
        let a = cos(r) * s, b = sin(r) * s
        let hw = Double(width) / 2, hh = Double(height) / 2
        return Affine(a: a, b: b, c: -b, d: a,
                      tx: canvasWidth / 2 + p.x - (a * hw - b * hh), ty: canvasHeight / 2 + p.y - (b * hw + a * hh))
    }
}

extension AnimDocument {
    func layerMatrix(_ layer: AnimLayer, at frame: Double) -> Affine { ownMatrix(layer, at: frame).then(groupMatrix(layer.group, at: frame)) }

    /// A layer's own movement, without its group's.
    func ownMatrix(_ layer: AnimLayer, at frame: Double) -> Affine {
        guard let m = layer.motion, !m.isEmpty else { return Affine() }
        return m.matrix(at: frame, width: Double(width), height: Double(height))
    }
    /// Size of the finished picture.
    var outputWidth: Int { camera?.width ?? width }
    var outputHeight: Int { camera?.height ?? height }
}
