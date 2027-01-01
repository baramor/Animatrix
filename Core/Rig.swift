import Foundation

/// A bone at rest, from its joint (`x`, `y`) to its tip, in the drawing's own pixels.
struct Bone: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var parent: UUID?
    var x: Double, y: Double
    var tipX: Double, tipY: Double
    /// Furthest it may turn from rest, in degrees.
    var minAngle: Double?
    var maxAngle: Double?
    /// Turns along with another bone by this fraction; negative turns against it.
    var follows: UUID?
    var followAmount = 0.5
    /// Body part, used by ready-made movements.
    var role: String?

    var length: Double { hypot(tipX - x, tipY - y) }
    var angle: Double { atan2(tipY - y, tipX - x) }
    func limit(_ a: Double) -> Double { min(max(a, minAngle ?? -.infinity), maxAngle ?? .infinity) }
}

struct BonePose: Codable, Hashable {
    /// Degrees from rest, relative to the parent.
    var rotation = 0.0
    var stretch = 1.0
    /// Movement, for bones without a parent.
    var x = 0.0
    var y = 0.0
    var isRest: Bool { self == BonePose() }
}

struct RigPose: Codable, Hashable {
    var bones: [UUID: BonePose] = [:]
    /// Bones whose tips stay planted while the rest of the body moves.
    var pins: Set<UUID> = []

    subscript(_ id: UUID) -> BonePose {
        get { bones[id] ?? BonePose() }
        set { bones[id] = newValue.isRest ? nil : newValue }
    }
    /// Shapes are what matter here; a pin alone moves nothing.
    var isRest: Bool { bones.isEmpty }

    // Dictionaries keyed by UUID encode as flat arrays, which are hard to read back by hand.
    private enum Keys: String, CodingKey { case bones, pins }
    init(bones: [UUID: BonePose] = [:], pins: Set<UUID> = []) { self.bones = bones; self.pins = pins }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        for (k, v) in try c.decode([String: BonePose].self, forKey: .bones) { if let id = UUID(uuidString: k) { bones[id] = v } }
        pins = try c.decodeIfPresent(Set<UUID>.self, forKey: .pins) ?? []
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(Dictionary(uniqueKeysWithValues: bones.map { ($0.key.uuidString, $0.value) }), forKey: .bones)
        if !pins.isEmpty { try c.encode(pins.sorted { $0.uuidString < $1.uuidString }, forKey: .pins) }
    }
}

struct RigKey: Codable, Hashable, Identifiable {
    var id = UUID()
    var frame: Int
    var pose: RigPose
    var ease = Ease.easeInOut
}

struct NamedPose: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var pose: RigPose
}

struct Rig: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    /// Parents always come before their children.
    var bones: [Bone] = []
    /// Sorted by frame, one per frame.
    var keys: [RigKey] = []
    /// Starts over after the last key, for walks and other cycles.
    var repeats = false
    var poses: [NamedPose] = []
    /// How gradually joints bend. Low is stiff like paper, high is soft like rubber.
    var softness = 1.5

    func bone(_ id: UUID) -> Bone? { bones.first { $0.id == id } }
    func children(of id: UUID) -> [Bone] { bones.filter { $0.parent == id } }
    func bone(role: String) -> Bone? { bones.first { $0.role == role } }

    // MARK: Building

    mutating func add(_ b: Bone) { bones.append(b); sortBones() }

    /// Deletes a bone; its children attach to its parent.
    mutating func remove(_ id: UUID) {
        guard let gone = bone(id) else { return }
        for i in bones.indices {
            if bones[i].parent == id { bones[i].parent = gone.parent }
            if bones[i].follows == id { bones[i].follows = nil }
        }
        bones.removeAll { $0.id == id }
        for i in keys.indices { keys[i].pose.bones[id] = nil; keys[i].pose.pins.remove(id) }
        for i in poses.indices { poses[i].pose.bones[id] = nil; poses[i].pose.pins.remove(id) }
        sortBones()
    }

    func isAncestor(_ a: UUID, of b: UUID) -> Bool {
        var at = bone(b)?.parent
        while let p = at { if p == a { return true }; at = bone(p)?.parent }
        return false
    }

    /// Refuses a parent that would make a loop.
    mutating func setParent(_ parent: UUID?, of id: UUID) {
        guard parent != id, parent.map({ !isAncestor(id, of: $0) }) ?? true, let i = bones.firstIndex(where: { $0.id == id }) else { return }
        bones[i].parent = parent
        sortBones()
    }

    private mutating func sortBones() {
        var out: [Bone] = [], left = bones, placed = Set<UUID>()
        while !left.isEmpty {
            let ready = left.filter { $0.parent.map { p in placed.contains(p) || !left.contains { $0.id == p } } ?? true }
            guard !ready.isEmpty else { out += left; break }
            out += ready
            placed.formUnion(ready.map(\.id))
            left.removeAll { placed.contains($0.id) }
        }
        bones = out
    }

    /// Moves a joint at rest, taking along whatever is attached to it.
    mutating func moveJoint(of id: UUID, tip: Bool, x: Double, y: Double) {
        guard let b = bone(id) else { return }
        let old = tip ? (b.tipX, b.tipY) : (b.x, b.y)
        for i in bones.indices {
            if bones[i].id == id || bones[i].parent == id || b.parent == bones[i].id || (b.parent != nil && bones[i].parent == b.parent) {
                if hypot(bones[i].x - old.0, bones[i].y - old.1) < 0.5 { bones[i].x = x; bones[i].y = y }
                if hypot(bones[i].tipX - old.0, bones[i].tipY - old.1) < 0.5 { bones[i].tipX = x; bones[i].tipY = y }
            }
        }
    }

    mutating func transform(_ m: Affine) {
        for i in bones.indices {
            (bones[i].x, bones[i].y) = m.apply(bones[i].x, bones[i].y)
            (bones[i].tipX, bones[i].tipY) = m.apply(bones[i].tipX, bones[i].tipY)
        }
        for i in keys.indices { for k in keys[i].pose.bones.keys { keys[i].pose.bones[k]!.x *= m.a; keys[i].pose.bones[k]!.y *= m.d } }
        for i in poses.indices { for k in poses[i].pose.bones.keys { poses[i].pose.bones[k]!.x *= m.a; poses[i].pose.bones[k]!.y *= m.d } }
    }

    // MARK: Posing

    /// Where each bone carries the artwork attached to it.
    func transforms(_ pose: RigPose) -> [UUID: Affine] {
        var out: [UUID: Affine] = [:], turned: [UUID: Double] = [:]
        for b in bones {
            let p = pose[b.id]
            var r = p.rotation
            if let f = b.follows { r += pose[f].rotation * b.followAmount }
            let total = (b.parent.flatMap { turned[$0] } ?? 0) + b.limit(r) * .pi / 180
            turned[b.id] = total
            var at = b.parent.flatMap { out[$0] }?.apply(b.x, b.y) ?? (x: b.x, y: b.y)
            if b.parent == nil { at.x += p.x; at.y += p.y }
            // Stretch along the bone only: R(total) * S along the rest direction.
            let c = cos(b.angle), s = sin(b.angle), k = p.stretch - 1
            let sa = 1 + k * c * c, sb = k * c * s, sd = 1 + k * s * s
            let cr = cos(total), sr = sin(total)
            let a = cr * sa - sr * sb, bb = sr * sa + cr * sb, cc = cr * sb - sr * sd, d = sr * sb + cr * sd
            out[b.id] = Affine(a: a, b: bb, c: cc, d: d, tx: at.x - a * b.x - cc * b.y, ty: at.y - bb * b.x - d * b.y)
        }
        return out
    }

    func tip(_ id: UUID, _ t: [UUID: Affine]) -> (x: Double, y: Double) {
        guard let b = bone(id), let m = t[id] else { return (0, 0) }
        return m.apply(b.tipX, b.tipY)
    }
    func joint(_ id: UUID, _ t: [UUID: Affine]) -> (x: Double, y: Double) {
        guard let b = bone(id), let m = t[id] else { return (0, 0) }
        return m.apply(b.x, b.y)
    }

    /// The bones that bend when a tip is dragged: up the limb, stopping where the body branches.
    func limb(_ id: UUID) -> [UUID] {
        var out = [id], at = bone(id)
        while let p = at?.parent, let parent = bone(p), parent.parent != nil, children(of: p).count == 1, out.count < 6 {
            out.append(p)
            at = parent
        }
        return out
    }

    /// Bends a limb so its tip gets as near as it can to a point.
    func reach(_ id: UUID, x: Double, y: Double, from start: RigPose) -> RigPose {
        var pose = start
        let chain = limb(id)
        guard !chain.isEmpty else { return pose }
        func turn(_ b: UUID, _ radians: Double) {
            guard let bone = bone(b), radians.isFinite else { return }
            var p = pose[b]
            let follow = bone.follows.map { pose[$0].rotation * bone.followAmount } ?? 0
            p.rotation = bone.limit(p.rotation + follow + radians * 180 / .pi) - follow
            pose[b] = p
        }
        func between(_ a: (x: Double, y: Double), _ b: (x: Double, y: Double), about c: (x: Double, y: Double)) -> Double {
            let u = (a.x - c.x, a.y - c.y), v = (b.x - c.x, b.y - c.y)
            return atan2(u.0 * v.1 - u.1 * v.0, u.0 * v.0 + u.1 * v.1)
        }
        let goal = (x: x, y: y)
        if chain.count == 2 {
            // Two bones have an exact answer. Keep the knee or elbow bending the way it already does.
            let lower = chain[0], upper = chain[1]
            var t = transforms(pose)
            let a = joint(upper, t), b = joint(lower, t), c = tip(lower, t)
            let l1 = hypot(b.x - a.x, b.y - a.y), l2 = hypot(c.x - b.x, c.y - b.y)
            let d = min(max(hypot(x - a.x, y - a.y), abs(l1 - l2) + 0.01), l1 + l2 - 0.01)
            if l1 > 0.01 && l2 > 0.01 {
                var side = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
                if abs(side) < l1 * l2 * 0.01, let bone = bone(lower) { side = abs(bone.minAngle ?? -180) > abs(bone.maxAngle ?? 180) ? -1 : 1 }
                let now = between((a.x + (b.x - a.x) * 2, a.y + (b.y - a.y) * 2), c, about: b)
                let want = (.pi - acos(min(max((l1 * l1 + l2 * l2 - d * d) / (2 * l1 * l2), -1), 1))) * (side < 0 ? -1 : 1)
                turn(lower, want - now)
                t = transforms(pose)
                turn(upper, between(tip(lower, t), goal, about: a))
            }
        }
        // Finish with small turns up the limb, which also handles limits and longer limbs.
        for _ in 0..<60 {
            var t = transforms(pose)
            let e = tip(id, t)
            if hypot(e.x - x, e.y - y) < 0.05 { break }
            for b in chain {
                turn(b, between(tip(id, t), goal, about: joint(b, t)))
                t = transforms(pose)
            }
        }
        // Solving can wind a joint right round. Unwind it, or it would spin between poses.
        for b in chain {
            var p = pose[b]
            let old = start[b].rotation
            p.rotation -= ((p.rotation - old) / 360).rounded() * 360
            if let bone = bone(b), bone.limit(p.rotation) == p.rotation || bone.minAngle == nil { pose[b] = p }
        }
        return pose
    }

    /// Applies a change, then bends pinned limbs so their tips stay where they were.
    func keepingPins(_ pose: RigPose, except moved: UUID? = nil, _ change: (inout RigPose) -> Void) -> RigPose {
        let before = transforms(pose)
        var after = pose
        change(&after)
        for id in pose.pins where id != moved && bone(id) != nil {
            let p = tip(id, before)
            after = reach(id, x: p.x, y: p.y, from: after)
        }
        return after
    }

    func pose(at frame: Double) -> RigPose {
        guard let first = keys.first, let last = keys.last else { return RigPose() }
        var frame = frame
        if repeats, last.frame > first.frame, frame > Double(last.frame) {
            frame = Double(first.frame) + (frame - Double(first.frame)).truncatingRemainder(dividingBy: Double(last.frame - first.frame))
        }
        if frame <= Double(first.frame) { return first.pose }
        if frame >= Double(last.frame) { return last.pose }
        let i = keys.lastIndex { Double($0.frame) <= frame }!
        let a = keys[i], b = keys[i + 1]
        let t = a.ease.value((frame - Double(a.frame)) / Double(b.frame - a.frame))
        if t == 0 { return a.pose }
        if t == 1 { return b.pose }
        var out = RigPose(pins: a.pose.pins)
        for id in Set(a.pose.bones.keys).union(b.pose.bones.keys) {
            let p = a.pose[id], q = b.pose[id]
            func mix(_ x: Double, _ y: Double) -> Double { x + (y - x) * t }
            out[id] = BonePose(rotation: mix(p.rotation, q.rotation), stretch: max(0.05, mix(p.stretch, q.stretch)), x: mix(p.x, q.x), y: mix(p.y, q.y))
        }
        // Without this, a planted foot would slide between keys while the body moves.
        if !a.pose.pins.isEmpty {
            let ta = transforms(a.pose), tb = transforms(b.pose)
            for id in a.pose.pins.sorted(by: { $0.uuidString < $1.uuidString }) where bone(id) != nil {
                let p = tip(id, ta), q = tip(id, tb)
                out = reach(id, x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t, from: out)
            }
        }
        return out
    }

    mutating func set(_ pose: RigPose, at frame: Int) {
        if let i = keys.firstIndex(where: { $0.frame == frame }) { keys[i].pose = pose } else {
            keys.insert(RigKey(frame: max(0, frame), pose: pose), at: keys.firstIndex { $0.frame > frame } ?? keys.count)
        }
    }
}

// MARK: - Skinning

/// Which bones move each part of a drawing, on a grid laid over the artwork.
struct Skin {
    /// Squares of the drawing that hold paint.
    struct Cells: Equatable {
        var x = 0.0, y = 0.0
        var size = 8.0
        var columns = 0, rows = 0
        var filled: [Bool] = []

        init(box: CGRect, size: Double) {
            self.size = size
            // A spare ring keeps soft edges inside the grid.
            x = (Double(box.minX) / size).rounded(.down) * size - size
            y = (Double(box.minY) / size).rounded(.down) * size - size
            columns = Int(((Double(box.maxX) - x) / size).rounded(.up)) + 1
            rows = Int(((Double(box.maxY) - y) / size).rounded(.up)) + 1
            filled = [Bool](repeating: false, count: columns * rows)
        }
        static func size(for box: CGRect) -> Double { max(4, (Double(max(box.width, box.height)) / 72).rounded(.up)) }

        mutating func fill(_ px: Double, _ py: Double) {
            let c = Int((px - x) / size), r = Int((py - y) / size)
            if c >= 0 && r >= 0 && c < columns && r < rows { filled[r * columns + c] = true }
        }

        init?(_ art: VectorArt) {
            guard let box = art.bounds, box.width > 0 || box.height > 0 else { return nil }
            self.init(box: box, size: Self.size(for: box))
            for s in art.shapes where !s.nodes.isEmpty {
                let pts = s.flattened()
                for (a, b) in zip(pts, pts.dropFirst() + [pts.last!]) {
                    let n = max(1, Int((hypot(b.x - a.x, b.y - a.y) / size * 2).rounded(.up)))
                    for k in 0...n {
                        let t = Double(k) / Double(n), px = a.x + (b.x - a.x) * t, py = a.y + (b.y - a.y) * t
                        let r = s.stroke == nil ? 0 : s.width * (a.w + (b.w - a.w) * t) / 2, steps = Int((r / size * 2).rounded(.up))
                        for i in -steps...steps { for j in -steps...steps where i * i + j * j <= steps * steps { fill(px + Double(i) * size / 2, py + Double(j) * size / 2) } }
                    }
                }
                guard s.fill != nil else { continue }
                for r in 0..<rows { for c in 0..<columns where !filled[r * columns + c] {
                    if s.isInside(x + (Double(c) + 0.5) * size, y + (Double(r) + 0.5) * size) { filled[r * columns + c] = true }
                } }
            }
        }
    }

    let cells: Cells
    /// Bones in the order the weights use.
    let bones: [UUID]
    /// Automatic weights: `bones.count` values for each grid corner.
    private let auto: [Float]
    /// The strongest few bones at each corner.
    private(set) var picks: [[(bone: Int, weight: Double)]] = []

    var corners: Int { (cells.columns + 1) * (cells.rows + 1) }
    func corner(_ i: Int) -> (x: Double, y: Double) { (cells.x + Double(i % (cells.columns + 1)) * cells.size, cells.y + Double(i / (cells.columns + 1)) * cells.size) }

    /// `allowed` limits which bones may move this artwork, as for an arm on its own layer.
    init(cells: Cells, rig: Rig, allowed: [UUID]? = nil, dabs: [WeightDab] = []) {
        self.cells = cells
        let use = rig.bones.filter { allowed == nil || allowed!.isEmpty || allowed!.contains($0.id) }
        let list = use.isEmpty ? rig.bones : use
        bones = list.map(\.id)
        auto = Self.automatic(cells, list, softness: rig.softness)
        paint(dabs)
    }

    private static func automatic(_ g: Cells, _ bones: [Bone], softness: Double) -> [Float] {
        let n = g.columns * g.rows, m = bones.count, w = g.columns
        var cell = [Float](repeating: 0, count: n * m)
        guard m > 0 else { return [] }
        let filled = g.filled.indices.filter { g.filled[$0] }
        for (b, bone) in bones.enumerated() {
            // Distance travelled through the paint, so an arm beside the body isn't pulled along by it.
            func straight(_ i: Int) -> Double {
                let px = g.x + (Double(i % w) + 0.5) * g.size, py = g.y + (Double(i / w) + 0.5) * g.size
                let dx = bone.tipX - bone.x, dy = bone.tipY - bone.y, l = dx * dx + dy * dy
                let t = l > 0 ? min(max(((px - bone.x) * dx + (py - bone.y) * dy) / l, 0), 1) : 0
                return hypot(px - bone.x - dx * t, py - bone.y - dy * t) / g.size
            }
            var d = [Double](repeating: .infinity, count: n), heap = Heap()
            var closest = (cell: -1, distance: Double.infinity)
            for i in filled {
                let s = straight(i)
                if s < closest.distance { closest = (i, s) }
                if s <= 0.75 { d[i] = s; heap.push(s, i) }
            }
            if heap.isEmpty, closest.cell >= 0 { d[closest.cell] = closest.distance; heap.push(closest.distance, closest.cell) }
            while let (at, i) = heap.pop() {
                if at > d[i] { continue }
                let c = i % w, r = i / w
                for dr in -1...1 { for dc in -1...1 where dr != 0 || dc != 0 {
                    let cc = c + dc, rr = r + dr
                    guard cc >= 0, rr >= 0, cc < w, rr < g.rows else { continue }
                    let j = rr * w + cc
                    guard g.filled[j] else { continue }
                    let next = at + (dr != 0 && dc != 0 ? 1.4142 : 1)
                    if next < d[j] { d[j] = next; heap.push(next, j) }
                } }
            }
            for i in filled {
                // Separate islands of paint fall back to plain distance, heavily discounted.
                let far = d[i].isFinite ? d[i] : straight(i) * 3 + 20
                cell[i * m + b] = Float(1 / pow(far + max(0.2, softness), 4))
            }
        }
        for i in filled {
            let total = (0..<m).reduce(Float(0)) { $0 + cell[i * m + $1] }
            if total > 0 { for b in 0..<m { cell[i * m + b] /= total } }
        }
        // Corners average the squares around them; empty corners copy inward neighbors.
        let cw = w + 1, count = cw * (g.rows + 1)
        var out = [Float](repeating: 0, count: count * m), known = [Bool](repeating: false, count: count)
        for r in 0...g.rows { for c in 0...w {
            var hits: Float = 0
            let k = r * cw + c
            for (cc, rr) in [(c - 1, r - 1), (c, r - 1), (c - 1, r), (c, r)] where cc >= 0 && rr >= 0 && cc < w && rr < g.rows && g.filled[rr * w + cc] {
                hits += 1
                for b in 0..<m { out[k * m + b] += cell[(rr * w + cc) * m + b] }
            }
            if hits > 0 { known[k] = true; for b in 0..<m { out[k * m + b] /= hits } }
        } }
        for _ in 0..<2 {
            let was = known
            for r in 0...g.rows { for c in 0...w where !was[r * cw + c] {
                var hits: Float = 0
                let k = r * cw + c
                for (cc, rr) in [(c - 1, r), (c + 1, r), (c, r - 1), (c, r + 1), (c - 1, r - 1), (c + 1, r + 1), (c - 1, r + 1), (c + 1, r - 1)] where cc >= 0 && rr >= 0 && cc <= w && rr <= g.rows && was[rr * cw + cc] {
                    hits += 1
                    for b in 0..<m { out[k * m + b] += out[(rr * cw + cc) * m + b] }
                }
                if hits > 0 { known[k] = true; for b in 0..<m { out[k * m + b] /= hits } }
            } }
        }
        return out
    }

    /// Adds hand-painted corrections on top of the automatic weights.
    mutating func paint(_ dabs: [WeightDab]) {
        let m = bones.count
        guard m > 0 else { picks = [[(bone: Int, weight: Double)]](repeating: [], count: corners); return }
        var w = auto
        let cw = cells.columns + 1
        for d in dabs {
            guard let b = bones.firstIndex(of: d.bone), d.radius > 0 else { continue }
            let c0 = max(0, Int((d.x - d.radius - cells.x) / cells.size)), c1 = min(cells.columns, Int((d.x + d.radius - cells.x) / cells.size) + 1)
            let r0 = max(0, Int((d.y - d.radius - cells.y) / cells.size)), r1 = min(cells.rows, Int((d.y + d.radius - cells.y) / cells.size) + 1)
            guard c0 <= c1, r0 <= r1 else { continue }
            for r in r0...r1 { for c in c0...c1 {
                let k = r * cw + c, p = corner(k), away = hypot(p.x - d.x, p.y - d.y) / d.radius
                guard away < 1 else { continue }
                let f = Float(pow(1 - away * away, 2) * min(abs(d.strength), 1))
                if d.strength >= 0 {
                    for q in 0..<m { w[k * m + q] *= 1 - f }
                    w[k * m + b] += f
                } else {
                    // Taking a bone away hands its share to the others.
                    let taken = w[k * m + b] * f, others = (0..<m).reduce(Float(0)) { $0 + ($1 == b ? 0 : w[k * m + $1]) }
                    guard others > 1e-6 else { continue }
                    w[k * m + b] -= taken
                    for q in 0..<m where q != b { w[k * m + q] += taken * w[k * m + q] / others }
                }
            } }
        }
        picks = (0..<corners).map { k in
            var top = (0..<m).map { (bone: $0, weight: Double(w[k * m + $0])) }.filter { $0.weight > 0.004 }.sorted { $0.weight > $1.weight }
            if top.count > 4 { top.removeLast(top.count - 4) }
            let sum = top.reduce(0) { $0 + $1.weight }
            return sum > 0 ? top.map { (bone: $0.bone, weight: $0.weight / sum) } : []
        }
    }

    func weight(_ corner: Int, _ bone: UUID) -> Double {
        guard let b = bones.firstIndex(of: bone) else { return 0 }
        return picks[corner].first { $0.bone == b }?.weight ?? 0
    }

    private func move(_ k: Int, _ x: Double, _ y: Double, _ t: [Affine]) -> (x: Double, y: Double) {
        guard !picks[k].isEmpty else { return (x, y) }
        var ox = 0.0, oy = 0.0
        for p in picks[k] { let q = t[p.bone].apply(x, y); ox += q.x * p.weight; oy += q.y * p.weight }
        return (ox, oy)
    }

    func ordered(_ t: [UUID: Affine]) -> [Affine] { bones.map { t[$0] ?? Affine() } }

    /// Every grid corner, moved.
    func posed(_ t: [Affine]) -> [(x: Double, y: Double)] { (0..<corners).map { let p = corner($0); return move($0, p.x, p.y, t) } }

    /// Any point of the drawing, moved.
    func deform(_ x: Double, _ y: Double, _ t: [Affine]) -> (x: Double, y: Double) {
        guard cells.columns > 0 else { return (x, y) }
        let u = min(max((x - cells.x) / cells.size, 0), Double(cells.columns) - 1e-6), v = min(max((y - cells.y) / cells.size, 0), Double(cells.rows) - 1e-6)
        let c = Int(u), r = Int(v), fu = u - Double(c), fv = v - Double(r), cw = cells.columns + 1
        var ox = 0.0, oy = 0.0, sum = 0.0
        for (k, w) in [(r * cw + c, (1 - fu) * (1 - fv)), (r * cw + c + 1, fu * (1 - fv)), ((r + 1) * cw + c, (1 - fu) * fv), ((r + 1) * cw + c + 1, fu * fv)] where w > 0 && !picks[k].isEmpty {
            let p = move(k, x, y, t)
            ox += p.x * w; oy += p.y * w; sum += w
        }
        return sum > 0 ? (ox / sum, oy / sum) : (x, y)
    }

    func deform(_ art: VectorArt, _ t: [Affine]) -> VectorArt {
        var art = art
        let piece = cells.size * 5
        for i in art.shapes.indices {
            var s = art.shapes[i]
            // Long stretches need extra points before they can bend.
            var k = 0
            while k < s.segmentCount && s.nodes.count < 600 {
                let (a, b) = s.ends(k)
                let l = hypot(a.outX, a.outY) + hypot(b.x + b.inX - a.x - a.outX, b.y + b.inY - a.y - a.outY) + hypot(b.inX, b.inY)
                let n = Int((l / piece).rounded(.up))
                if n > 1 {
                    if a.outX == 0 && a.outY == 0 && b.inX == 0 && b.inY == 0 {
                        // Give straight lines handles, or the pieces would show as kinks.
                        let j = (k + 1) % s.nodes.count, dx = (b.x - a.x) / 3, dy = (b.y - a.y) / 3
                        s.nodes[k].outX = dx; s.nodes[k].outY = dy; s.nodes[j].inX = -dx; s.nodes[j].inY = -dy
                    }
                    for q in 0..<(n - 1) { s.split(k + q, 1 / Double(n - q)) }
                    k += n
                } else { k += 1 }
            }
            for j in s.nodes.indices {
                let n = s.nodes[j], p = deform(n.x, n.y, t)
                s.nodes[j].x = p.x; s.nodes[j].y = p.y
                if n.inX != 0 || n.inY != 0 { let q = deform(n.x + n.inX, n.y + n.inY, t); s.nodes[j].inX = q.x - p.x; s.nodes[j].inY = q.y - p.y }
                if n.outX != 0 || n.outY != 0 { let q = deform(n.x + n.outX, n.y + n.outY, t); s.nodes[j].outX = q.x - p.x; s.nodes[j].outY = q.y - p.y }
            }
            art.shapes[i] = s
        }
        return art
    }

    /// Smallest-first queue for spreading distances.
    private struct Heap {
        private var items: [(Double, Int)] = []
        var isEmpty: Bool { items.isEmpty }
        mutating func push(_ d: Double, _ v: Int) {
            items.append((d, v))
            var i = items.count - 1
            while i > 0, items[i].0 < items[(i - 1) / 2].0 { items.swapAt(i, (i - 1) / 2); i = (i - 1) / 2 }
        }
        mutating func pop() -> (Double, Int)? {
            guard let top = items.first else { return nil }
            let last = items.removeLast()
            if items.isEmpty { return top }
            items[0] = last
            var i = 0
            while true {
                var s = i
                for c in [2 * i + 1, 2 * i + 2] where c < items.count && items[c].0 < items[s].0 { s = c }
                if s == i { return top }
                items.swapAt(i, s)
                i = s
            }
        }
    }
}

/// One touch of the weight brush. Negative strength takes the bone's influence away.
struct WeightDab: Codable, Hashable {
    var bone: UUID
    var x: Double, y: Double
    var radius: Double
    var strength: Double
}

extension AnimDocument {
    func rigIndex(_ id: UUID?) -> Int? { id.flatMap { id in rigs?.firstIndex { $0.id == id } } }
    func rig(for layer: AnimLayer) -> Rig? { rigIndex(layer.rig).map { rigs![$0] } }
    /// Rigs with at least one layer attached.
    var usedRigs: [Rig] { (rigs ?? []).filter { r in layers.contains { $0.rig == r.id } || allGroups.contains { $0.rig == r.id } } }

    /// Vector artwork bent by its layer's rig.
    func posedArt(_ layer: AnimLayer, at frame: Int) -> VectorArt? {
        guard let art = art(layer, at: frame) else { return nil }
        guard let rig = rig(for: layer), !rig.bones.isEmpty, let cells = Skin.Cells(art) else { return art }
        let pose = rig.pose(at: Double(frame))
        if pose.isRest { return art }
        let skin = Skin(cells: cells, rig: rig, allowed: layer.rigBones, dabs: layer.weights ?? [])
        return skin.deform(art, skin.ordered(rig.transforms(pose)))
    }
}

// MARK: - Ready-made skeleton and movements

enum RigLibrary {
    /// A person standing inside a box, facing the viewer or to the side.
    static func person(in box: CGRect) -> Rig {
        var rig = Rig(name: "Character")
        func p(_ u: Double, _ v: Double) -> (Double, Double) { (Double(box.minX) + u * Double(box.width), Double(box.minY) + v * Double(box.height)) }
        @discardableResult
        func bone(_ name: String, _ role: String, _ parent: UUID?, _ a: (Double, Double), _ b: (Double, Double), _ limits: ClosedRange<Double>? = nil) -> UUID {
            let s = p(a.0, a.1), t = p(b.0, b.1)
            let b = Bone(name: name, parent: parent, x: s.0, y: s.1, tipX: t.0, tipY: t.1, minAngle: limits?.lowerBound, maxAngle: limits?.upperBound, role: role)
            rig.add(b)
            return b.id
        }
        let hips = bone("Hips", "hips", nil, (0.5, 0.56), (0.5, 0.49))
        let spine = bone("Body", "spine", hips, (0.5, 0.49), (0.5, 0.27))
        bone("Head", "head", spine, (0.5, 0.27), (0.5, 0.04))
        for (side, name, s) in [("L", "Left", -1.0), ("R", "Right", 1.0)] {
            let arm = bone("\(name) Upper Arm", "arm.\(side)", spine, (0.5 + s * 0.15, 0.30), (0.5 + s * 0.27, 0.43))
            let fore = bone("\(name) Forearm", "forearm.\(side)", arm, (0.5 + s * 0.27, 0.43), (0.5 + s * 0.35, 0.55))
            bone("\(name) Hand", "hand.\(side)", fore, (0.5 + s * 0.35, 0.55), (0.5 + s * 0.38, 0.61))
            let thigh = bone("\(name) Thigh", "thigh.\(side)", hips, (0.5 + s * 0.07, 0.56), (0.5 + s * 0.09, 0.75))
            let shin = bone("\(name) Shin", "shin.\(side)", thigh, (0.5 + s * 0.09, 0.75), (0.5 + s * 0.10, 0.94))
            bone("\(name) Foot", "foot.\(side)", shin, (0.5 + s * 0.10, 0.94), (0.5 + s * 0.17, 0.98))
        }
        return rig
    }

    enum Move: String, CaseIterable, Identifiable {
        case walkRight, walkLeft, run, idle, wave, jump
        var id: String { rawValue }
        var title: String {
            switch self {
            case .walkRight: return "Walk, Facing Right"
            case .walkLeft: return "Walk, Facing Left"
            case .run: return "Run, Facing Right"
            case .idle: return "Stand and Breathe"
            case .wave: return "Wave"
            case .jump: return "Jump"
            }
        }
        var repeats: Bool { self != .jump }
        /// Seconds for one cycle.
        var seconds: Double {
            switch self {
            case .walkRight, .walkLeft: return 1
            case .run: return 0.6
            case .idle: return 2.5
            case .wave: return 1
            case .jump: return 1.2
            }
        }
    }

    /// Keys for one cycle, for whichever body parts the rig has.
    static func keys(_ move: Move, for rig: Rig, start: Int, fps: Int) -> [RigKey] {
        let steps = move == .idle || move == .wave ? 4 : 8
        let length = max(steps, Int((move.seconds * Double(fps)).rounded()))
        let tall = max(1, (rig.bones.flatMap { [$0.y, $0.tipY] }.max() ?? 1) - (rig.bones.flatMap { [$0.y, $0.tipY] }.min() ?? 0))
        let turn = 2 * Double.pi
        return (0...steps).map { i in
            let t = Double(i) / Double(steps)
            var pose = RigPose()
            func set(_ role: String, _ degrees: Double) { if let b = rig.bone(role: role), abs(degrees) > 1e-9 { pose[b.id].rotation = degrees } }
            func lift(_ y: Double) { if let b = rig.bone(role: "hips"), abs(y) > 1e-9 { pose[b.id].y = y * tall } }
            switch move {
            case .walkRight, .walkLeft, .run:
                let isRun = move == .run, f = move == .walkLeft ? -1.0 : 1.0
                for (side, phase) in [("L", 0.0), ("R", 0.5)] {
                    let a = turn * (t + phase), swing = max(0, sin(a))
                    set("thigh.\(side)", f * ((isRun ? 38 : 24) * cos(a) - (isRun ? 14 : 4) * swing))
                    set("shin.\(side)", f * ((isRun ? 85 : 48) * swing + (isRun ? 14 : 4)))
                    set("foot.\(side)", f * (-14 * cos(a) + 10 * swing))
                    set("arm.\(side)", f * -(isRun ? 40 : 22) * cos(a))
                    set("forearm.\(side)", f * -((isRun ? 75 : 16) + 10 * max(0, cos(a))))
                }
                set("spine", f * (isRun ? 10 : 3))
                set("head", f * (isRun ? -8 : -2))
                lift((isRun ? 0.03 : 0.013) * cos(2 * turn * t))
            case .idle:
                let b = (1 - cos(turn * t)) / 2
                set("spine", 1.2 * b); set("head", -1.8 * b)
                set("arm.L", 3 * b); set("arm.R", -3 * b)
            case .wave:
                let w = sin(turn * t)
                set("arm.R", -115); set("forearm.R", -28 + 26 * w); set("hand.R", 14 * w); set("head", 3 * w)
            case .jump:
                let crouch = max(0, sin(turn * min(t / 0.35, 1) / 2)) + (t > 0.72 ? 0.7 * sin(.pi * (t - 0.72) / 0.28) : 0)
                let air = t > 0.3 && t < 0.78 ? sin(.pi * (t - 0.3) / 0.48) : 0
                lift(0.09 * crouch - 0.24 * air)
                for (side, s) in [("L", 1.0), ("R", -1.0)] {
                    set("thigh.\(side)", s * 38 * crouch); set("shin.\(side)", -s * 74 * crouch); set("foot.\(side)", s * 36 * crouch)
                    set("arm.\(side)", s * (100 * air - 10 * crouch))
                }
            }
            return RigKey(frame: start + Int((Double(i) * Double(length) / Double(steps)).rounded()), pose: pose, ease: move == .walkRight || move == .walkLeft || move == .run ? .linear : .easeInOut)
        }
    }
}
