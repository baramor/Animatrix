import Foundation

/// Every timeline edit. Each one leaves exposures sorted and non-overlapping.
extension AnimLayer {
    func exposureIndex(at frame: Int) -> Int? { exposures.firstIndex { $0.contains(frame) } }
    /// Drawings are in order and never overlap, so halving the list finds one quickly in long films.
    func exposure(at frame: Int) -> Exposure? {
        var low = 0, high = exposures.count
        while low < high {
            let mid = (low + high) / 2
            if exposures[mid].start <= frame { low = mid + 1 } else { high = mid }
        }
        return low > 0 && exposures[low - 1].contains(frame) ? exposures[low - 1] : nil
    }

    /// Adds a drawing after the one at `frame`, pushing later drawings along.
    /// On an empty cell the drawing goes right there and nothing moves.
    /// Returns the frame the new drawing starts on.
    @discardableResult
    mutating func addDrawing(_ drawing: UUID, at frame: Int, length: Int) -> Int {
        let length = max(1, length)
        if let i = exposureIndex(at: frame) {
            let start = exposures[i].end
            shift(from: i + 1, by: length)
            exposures.insert(Exposure(drawing: drawing, start: start, length: length), at: i + 1)
            return start
        }
        let frame = max(0, frame)
        let next = exposures.firstIndex { $0.start > frame } ?? exposures.count
        let room = next < exposures.count ? exposures[next].start - frame : length
        exposures.insert(Exposure(drawing: drawing, start: frame, length: min(length, room)), at: next)
        return frame
    }

    /// Removes a drawing. `closingGap` pulls later drawings back.
    mutating func removeExposure(_ id: UUID, closingGap: Bool) {
        guard let i = exposures.firstIndex(where: { $0.id == id }) else { return }
        let length = exposures[i].length
        exposures.remove(at: i)
        if closingGap { shift(from: i, by: -length) }
    }

    /// Changes how long a drawing holds. Empty space after it is used up first; drawings right behind it move along.
    mutating func setLength(of id: UUID, to length: Int) {
        guard let i = exposures.firstIndex(where: { $0.id == id }) else { return }
        let delta = max(1, length) - exposures[i].length
        let gap = i + 1 < exposures.count ? exposures[i + 1].start - exposures[i].end : 0
        exposures[i].length += delta
        shift(from: i + 1, by: delta > 0 ? max(0, delta - gap) : (gap == 0 ? delta : 0))
    }

    /// Drags a drawing's end. Its start never moves.
    /// With `keepsOthers`, no other drawing changes: it stops at the next one, and shortening it leaves a gap.
    /// Otherwise the drawings right behind it stay attached and move along.
    mutating func dragEnd(of id: UUID, to end: Int, keepsOthers: Bool) {
        guard let i = exposures.firstIndex(where: { $0.id == id }) else { return }
        let end = max(exposures[i].start + 1, end)
        guard keepsOthers else { setLength(of: id, to: end - exposures[i].start); return }
        let most = i + 1 < exposures.count ? exposures[i + 1].start : Int.max
        exposures[i].length = min(end, most) - exposures[i].start
    }

    /// Drags a drawing's start. Its end never moves, and neither does anything after it.
    /// With `keepsOthers`, it stops at the drawing before. Otherwise a drawing right before it stays attached:
    /// it holds longer to fill in, or gives up frames, down to its last one.
    mutating func dragStart(of id: UUID, to start: Int, keepsOthers: Bool) {
        guard let i = exposures.firstIndex(where: { $0.id == id }) else { return }
        let e = exposures[i], before = i > 0 ? exposures[i - 1] : nil
        let least = before.map { keepsOthers ? $0.end : $0.start + 1 } ?? 0
        let start = min(max(start, least), e.end - 1)
        if let before, !keepsOthers, before.end == e.start || start < before.end { exposures[i - 1].length = start - before.start }
        exposures[i].start = start
        exposures[i].length = e.end - start
    }

    /// Lifts a drawing out and drops it at `frame`. Landing on another drawing
    /// inserts before or after it, whichever edge is nearer.
    mutating func move(_ id: UUID, toFrame frame: Int) {
        guard let i = exposures.firstIndex(where: { $0.id == id }) else { return }
        var moving = exposures[i]
        guard !moving.contains(frame) else { return }
        // Work in frames as they are once the drawing has been lifted out.
        var target = frame
        if frame >= moving.end { target -= moving.length }
        removeExposure(id, closingGap: true)
        target = max(0, target)
        if let hit = exposureIndex(at: target) {
            let e = exposures[hit]
            let after = frame >= moving.end ? true : target - e.start >= (e.length + 1) / 2 && e.length > 1
            let at = after ? hit + 1 : hit
            moving.start = after ? e.end : e.start
            shift(from: at, by: moving.length)
            exposures.insert(moving, at: at)
        } else {
            let at = exposures.firstIndex { $0.start > target } ?? exposures.count
            moving.start = target
            if at < exposures.count, exposures[at].start < moving.end {
                shift(from: at, by: moving.end - exposures[at].start)
            }
            exposures.insert(moving, at: at)
        }
    }

    /// Splits a hold so `frame` begins a separate drawing.
    /// Returns the source drawing to copy, or nil if there is nothing to split.
    mutating func splitHold(at frame: Int, newDrawing: UUID) -> UUID? {
        guard let i = exposureIndex(at: frame), exposures[i].start < frame else { return nil }
        let tail = exposures[i].end - frame
        exposures[i].length -= tail
        exposures.insert(Exposure(drawing: newDrawing, start: frame, length: tail), at: i + 1)
        return exposures[i].drawing
    }

    /// Re-exposes the whole layer on ones, twos, threes and so on.
    mutating func retime(framesPerDrawing n: Int) {
        guard var cursor = exposures.first?.start else { return }
        for i in exposures.indices {
            exposures[i].start = cursor
            exposures[i].length = max(1, n)
            cursor += max(1, n)
        }
    }

    /// Appends linked copies of every drawing. Editing one edits them all.
    mutating func repeatCycle(times: Int) {
        guard let first = exposures.first?.start, let end = exposures.last?.end, times > 0 else { return }
        let cycle = exposures
        for n in 1...times {
            let offset = (end - first) * n
            exposures += cycle.map { Exposure(drawing: $0.drawing, start: $0.start + offset, length: $0.length) }
        }
    }

    /// The nearest different drawings around `frame`, closest first.
    func neighbors(of frame: Int, before: Int, after: Int) -> (previous: [Exposure], next: [Exposure]) {
        let current = exposure(at: frame)
        let past = exposures.filter { $0.end <= frame && $0.id != current?.id }.suffix(max(0, before)).reversed()
        let future = exposures.filter { $0.start > frame }.prefix(max(0, after))
        return (past.filter { $0.drawing != current?.drawing }, future.filter { $0.drawing != current?.drawing })
    }

    /// Stretches the last drawing so it is still on screen at `frame`.
    mutating func holdLast(through frame: Int) {
        guard let last = exposures.indices.last, exposures[last].end <= frame else { return }
        exposures[last].length = frame - exposures[last].start + 1
    }

    private mutating func shift(from index: Int, by delta: Int) {
        guard index < exposures.count else { return }
        for j in index..<exposures.count { exposures[j].start += delta }
    }
}

struct OnionSettings: Codable, Hashable {
    var isOn = true
    var showPrevious = true
    var showNext = true
    var previousCount = 2
    var nextCount = 1
    var opacity = 0.35
    var previousColor = RGBA(r: 0.90, g: 0.28, b: 0.24)
    var nextColor = RGBA(r: 0.20, g: 0.62, b: 0.45)

    /// Skins fade with distance; `step` 0 is the nearest drawing.
    func opacity(step: Int, of count: Int) -> Double {
        opacity * (1 - Double(step) / Double(max(1, count)) * 0.75)
    }
}

/// Turns elapsed time into a frame number, so playback keeps speed with the
/// clock and skips frames rather than slowing down.
struct PlaybackClock {
    let range: FrameRange
    let fps: Double
    let loops: Bool
    let startFrame: Int
    private(set) var shown: Int
    private(set) var dropped = 0
    private var lastTick = 0

    init(range: FrameRange, startFrame: Int, fps: Double, loops: Bool) {
        self.range = range
        self.fps = fps
        self.loops = loops
        self.startFrame = min(max(startFrame, range.first), range.last)
        shown = self.startFrame
    }

    /// Returns the frame to show, or nil once a non-looping playback has ended.
    mutating func advance(to elapsed: Double) -> Int? {
        let tick = max(lastTick, Int((elapsed * fps + 1e-6).rounded(.down)))
        dropped += max(0, tick - lastTick - 1)
        lastTick = tick
        let position = startFrame - range.first + tick
        if !loops && position >= range.count { return nil }
        shown = range.first + position % range.count
        return shown
    }
}
