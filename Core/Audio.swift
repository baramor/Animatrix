import Foundation

/// Decoded sound. Samples are 16-bit to keep long recordings affordable.
struct Sound {
    static let rate = 44_100.0
    /// Loudest sample in each hundredth of a second, 0...1, for drawing.
    static let peaksPerSecond = 100

    let left: [Int16]
    /// Empty for mono sound.
    let right: [Int16]
    let peaks: [Float]

    var duration: Double { Double(left.count) / Self.rate }

    init(left: [Int16], right: [Int16] = []) {
        self.left = left
        self.right = right.count == left.count ? right : []
        let step = Int(Self.rate) / Self.peaksPerSecond
        var out: [Float] = []
        out.reserveCapacity(left.count / step + 1)
        left.withUnsafeBufferPointer { l in
            var i = 0
            while i < l.count {
                var top = 0
                for k in i..<min(l.count, i + step) { top = max(top, abs(Int(l[k]))) }
                out.append(Float(top) / 32768)
                i += step
            }
        }
        peaks = out
    }
}

struct AudioClip: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    /// File name inside the project's audio folder.
    var file: String
    var start: Int
    /// Seconds skipped at the beginning of the file.
    var offset = 0.0
    /// Seconds played.
    var duration: Double
    /// Length of the whole file in seconds.
    var fileDuration: Double
    var volume = 1.0
    var fadeIn = 0.0
    var fadeOut = 0.0

    func startTime(_ fps: Int) -> Double { Double(start) / Double(fps) }
    /// First frame after the clip ends.
    func end(_ fps: Int) -> Int { start + max(1, Int((duration * Double(fps)).rounded(.up))) }

    /// Loudness at a moment inside the clip.
    func gain(_ t: Double) -> Double {
        guard t >= 0, t < duration else { return 0 }
        var g = volume
        if fadeIn > 0 { g *= min(1, t / fadeIn) }
        if fadeOut > 0 { g *= min(1, (duration - t) / fadeOut) }
        return g
    }

    /// Moves the front edge, keeping the sound itself where it was in time.
    mutating func trimStart(to frame: Int, fps: Int) {
        let earliest = start - Int((offset * Double(fps)).rounded(.down))
        let latest = start + max(0, Int((duration * Double(fps)).rounded(.down)) - 1)
        let to = min(max(frame, max(0, earliest)), latest)
        let change = Double(to - start) / Double(fps)
        start = to
        offset = max(0, offset + change)
        duration -= change
    }

    mutating func trimEnd(to frame: Int, fps: Int) {
        let wanted = Double(frame - start) / Double(fps)
        duration = min(max(wanted, 1 / Double(fps)), fileDuration - offset)
    }

    /// Cuts the clip in two and returns the second half.
    mutating func split(at frame: Int, fps: Int) -> AudioClip? {
        let t = Double(frame - start) / Double(fps)
        guard t > 0, t < duration else { return nil }
        var tail = self
        tail.id = UUID()
        tail.start = frame
        tail.offset += t
        tail.duration -= t
        tail.fadeIn = 0
        duration = t
        fadeOut = 0
        return tail
    }
}

struct AudioTrack: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var isMuted = false
    var volume = 1.0
    var clips: [AudioClip] = []
}

enum AudioMixer {
    /// Mixes every track over a stretch of the film. Returns left and right channels.
    static func mix(_ tracks: [AudioTrack], sounds: [String: Sound], fps: Int, from: Double, duration: Double) -> (left: [Float], right: [Float]) {
        let n = max(0, Int((duration * Sound.rate).rounded()))
        var left = [Float](repeating: 0, count: n), right = left
        for track in tracks where !track.isMuted && track.volume > 0 {
            for clip in track.clips {
                guard let sound = sounds[clip.file], clip.volume > 0 else { continue }
                // Position of the clip's first sample within this stretch.
                let at = Int(((clip.startTime(fps) - from) * Sound.rate).rounded())
                let skip = Int((clip.offset * Sound.rate).rounded())
                let length = min(Int((clip.duration * Sound.rate).rounded()), sound.left.count - skip)
                let first = max(0, -at), last = min(length, n - at)
                guard first < last else { continue }
                let fades = clip.fadeIn > 0 || clip.fadeOut > 0
                let level = Float(clip.volume * track.volume) / 32768
                sound.left.withUnsafeBufferPointer { l in
                    sound.right.withUnsafeBufferPointer { r in
                        left.withUnsafeMutableBufferPointer { outL in
                            right.withUnsafeMutableBufferPointer { outR in
                                for i in first..<last {
                                    let g = fades ? Float(clip.gain(Double(i) / Sound.rate) * track.volume) / 32768 : level
                                    let a = Float(l[skip + i])
                                    outL[at + i] += a * g
                                    outR[at + i] += (r.isEmpty ? a : Float(r[skip + i])) * g
                                }
                            }
                        }
                    }
                }
            }
        }
        // Rounds off peaks gently where loud clips overlap.
        func limit(_ x: Float) -> Float {
            let a = abs(x)
            return a <= 0.8 ? x : (x < 0 ? -1 : 1) * (0.8 + 0.2 * (1 - exp(-(a - 0.8) / 0.2)))
        }
        for i in 0..<n { left[i] = limit(left[i]); right[i] = limit(right[i]) }
        return (left, right)
    }
}

// MARK: - Lip-sync

enum Mouth: String, Codable, CaseIterable, Identifiable {
    case rest, m, a, e, o, u, f, l
    var id: String { rawValue }
    /// What to say to make this shape.
    var title: String {
        switch self {
        case .rest: return "Rest"
        case .m: return "M B P"
        case .a: return "A"
        case .e: return "E"
        case .o: return "O"
        case .u: return "U W"
        case .f: return "F V"
        case .l: return "L T"
        }
    }
    var letter: String { self == .rest ? "–" : rawValue.uppercased() }
}

struct MouthMark: Hashable {
    var frame: Int
    var mouth: Mouth
}

enum LipSync {
    /// Suggests a mouth shape for each stretch of a clip. With `words`, shapes follow the
    /// spelling and the sound only sets the timing; otherwise they come from the sound alone.
    static func suggest(_ sound: Sound, clip: AudioClip, fps: Int, words: String = "") -> [MouthMark] {
        let rate = 11_025.0, step = Int(Sound.rate / rate)
        let first = Int(clip.offset * Sound.rate), last = min(sound.left.count, first + Int(clip.duration * Sound.rate))
        guard first < last else { return [] }
        // Averaging before thinning out the samples keeps high hiss from folding down.
        var x: [Float] = []
        x.reserveCapacity((last - first) / step)
        var i = first
        while i + step <= last {
            var sum: Float = 0
            for k in 0..<step { sum += Float(sound.left[i + k]) + (sound.right.isEmpty ? 0 : Float(sound.right[i + k])) }
            x.append(sum / Float(step) / 32768 / (sound.right.isEmpty ? 1 : 2))
            i += step
        }

        let hop = 0.01, count = Int(Double(x.count) / rate / hop)
        guard count > 0 else { return [] }
        var loud = [Float](repeating: 0, count: count)
        for k in 0..<count {
            let r = window(x.count, Double(k) * hop, 0.02, rate)
            var e: Float = 0
            for j in r { e += x[j] * x[j] }
            loud[k] = r.isEmpty ? 0 : sqrt(e / Float(r.count))
        }
        let sorted = loud.sorted()
        let top = sorted[min(count - 1, count * 95 / 100)], floor = sorted[count / 10]
        guard top > 0.004 else { return [MouthMark(frame: clip.start, mouth: .rest)] }
        let gate = max(top * 0.09, min(floor * 2.5, top * 0.25))
        let isLoud = loud.map { $0 > gate }

        var shapes = [Mouth](repeating: .rest, count: count)
        let spoken = words.trimmingCharacters(in: .whitespacesAndNewlines)
        if spoken.isEmpty {
            for k in 0..<count where isLoud[k] { shapes[k] = classify(x, at: Double(k) * hop, rate: rate) }
        } else {
            let plan = sounds(in: spoken), total = plan.reduce(0) { $0 + $1.weight }
            let voiced = isLoud.indices.filter { isLoud[$0] }
            if total > 0 {
                var ends: [Double] = [], sum = 0.0
                for p in plan { sum += p.weight; ends.append(sum / total) }
                var p = 0
                for (n, k) in voiced.enumerated() {
                    let t = (Double(n) + 0.5) / Double(voiced.count)
                    while p < plan.count - 1 && ends[p] < t { p += 1 }
                    shapes[k] = plan[p].mouth
                }
            }
        }
        // A brief dip between sounds is lips closing, not a pause.
        var k = 0
        while k < count {
            guard !isLoud[k] else { k += 1; continue }
            var end = k
            while end < count && !isLoud[end] { end += 1 }
            if k > 0 && end < count && Double(end - k) * hop < 0.13 {
                for j in k..<end { shapes[j] = spoken.isEmpty && Double(end - k) * hop >= 0.04 ? .m : shapes[k - 1] }
            }
            k = end
        }

        // One vote per film frame.
        let frames = clip.end(fps) - clip.start
        var perFrame: [Mouth] = []
        for f in 0..<frames {
            let a = Int(Double(f) / Double(fps) / hop), b = max(a + 1, Int(Double(f + 1) / Double(fps) / hop))
            var votes: [Mouth: Int] = [:]
            for j in a..<b where j < count { votes[shapes[j], default: 0] += 1 }
            // Closed lips and F are short but matter most to the eye.
            for q in [Mouth.m, .f] where votes[q] != nil { votes[q]! *= 2 }
            perFrame.append(votes.max { ($0.value, $1.key.rawValue) < ($1.value, $0.key.rawValue) }?.key ?? .rest)
        }
        return settle(perFrame, fps: fps).map { MouthMark(frame: $0.frame + clip.start, mouth: $0.mouth) }
    }

    /// Joins equal frames and drops shapes too brief to read.
    static func settle(_ frames: [Mouth], fps: Int) -> [MouthMark] {
        var runs: [(mouth: Mouth, length: Int)] = []
        for m in frames { if runs.last?.mouth == m { runs[runs.count - 1].length += 1 } else { runs.append((m, 1)) } }
        let least = max(1, Int((Double(fps) / 12).rounded()))
        var out: [(mouth: Mouth, length: Int)] = []
        for r in runs {
            let needed = r.mouth == .m || r.mouth == .f ? max(1, least / 2) : least
            if r.length < needed, let l = out.last { out[out.count - 1] = (l.mouth, l.length + r.length) }
            else if out.last?.mouth == r.mouth { out[out.count - 1].length += r.length }
            else { out.append(r) }
        }
        var at = 0
        return out.map { r in defer { at += r.length }; return MouthMark(frame: at, mouth: r.mouth) }
    }

    private static func window(_ n: Int, _ t: Double, _ length: Double, _ rate: Double) -> Range<Int> {
        let c = t * rate, h = length * rate / 2
        let a = min(max(0, Int(c - h)), n)
        return a..<max(a, min(n, Int(c + h)))
    }

    /// Guesses the shape from the two lowest resonances of the voice.
    static func classify(_ x: [Float], at t: Double, rate: Double) -> Mouth {
        let r = window(x.count, t, 0.032, rate)
        guard r.count > 100 else { return .rest }
        var crossings = 0
        for i in r.dropFirst() where (x[i] >= 0) != (x[i - 1] >= 0) { crossings += 1 }
        // Hiss crosses zero far more often than a voice does.
        if Double(crossings) / Double(r.count) * rate / 2 > 2600 { return .f }
        guard let (f1, f2) = formants(Array(x[r]), rate: rate) else { return .e }
        if f1 > 620 { return .a }
        if f2 > 1650 { return .e }
        if f1 < 435 && f2 < 1150 { return .u }
        if f2 < 1250 { return .o }
        return f1 > 520 ? .a : .l
    }

    /// The first two peaks of a smoothed spectrum, by linear prediction.
    static func formants(_ x: [Float], rate: Double) -> (Double, Double)? {
        let n = x.count, order = 12
        var w = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let v = Double(x[i]) - (i > 0 ? 0.95 * Double(x[i - 1]) : 0)
            w[i] = v * (0.54 - 0.46 * cos(2 * .pi * Double(i) / Double(n - 1)))
        }
        var r = [Double](repeating: 0, count: order + 1)
        for k in 0...order { for i in k..<n { r[k] += w[i] * w[i - k] } }
        guard r[0] > 1e-9 else { return nil }
        var a = [Double](repeating: 0, count: order + 1)
        a[0] = 1
        var error = r[0] * 1.0001
        for i in 1...order {
            var sum = r[i]
            for j in 1..<i { sum += a[j] * r[i - j] }
            let k = -sum / error
            var next = a
            for j in 1..<i { next[j] = a[j] + k * a[i - j] }
            next[i] = k
            a = next
            error *= 1 - k * k
            guard error > 0 else { return nil }
        }
        func power(_ hz: Double) -> Double {
            var re = 0.0, im = 0.0
            for (k, c) in a.enumerated() { let p = 2 * .pi * hz / rate * Double(k); re += c * cos(p); im -= c * sin(p) }
            return 1 / max(1e-12, re * re + im * im)
        }
        let spectrum = stride(from: 200.0, through: 3400, by: 20).map { ($0, power($0)) }
        var peaks: [Double] = []
        for i in 1..<spectrum.count - 1 where spectrum[i].1 > spectrum[i - 1].1 && spectrum[i].1 >= spectrum[i + 1].1 { peaks.append(spectrum[i].0) }
        guard let first = peaks.first else { return nil }
        return (first, peaks.first { $0 > first + 180 } ?? first + 900)
    }

    /// Mouth shapes for English spelling, with rough relative lengths.
    static func sounds(in text: String) -> [(mouth: Mouth, weight: Double)] {
        let pairs: [String: (Mouth, Double)] = [
            "th": (.l, 1), "sh": (.e, 1), "ch": (.e, 1), "ph": (.f, 1), "wh": (.u, 1), "qu": (.u, 1), "ck": (.e, 0.7), "ng": (.e, 0.8), "gh": (.e, 0.3),
            "oo": (.u, 2.2), "ew": (.u, 2), "ou": (.o, 2.2), "ow": (.o, 2.2), "oa": (.o, 2.2), "oi": (.o, 2.2), "oy": (.o, 2.2), "au": (.o, 2), "aw": (.o, 2),
            "ee": (.e, 2.2), "ea": (.e, 2.2), "ie": (.e, 2), "ei": (.e, 2), "ai": (.e, 2), "ay": (.e, 2), "ey": (.e, 2), "mm": (.m, 1), "pp": (.m, 1), "bb": (.m, 1),
            "ff": (.f, 1), "ll": (.l, 1), "tt": (.l, 1), "dd": (.l, 1), "nn": (.l, 1),
        ]
        var out: [(Mouth, Double)] = []
        for word in text.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "'" }) {
            let c = Array(word.filter(\.isLetter))
            var i = 0
            while i < c.count {
                if i + 1 < c.count, let p = pairs[String(c[i...i + 1])] { out.append(p); i += 2; continue }
                let isLast = i == c.count - 1
                switch c[i] {
                case "m", "b", "p": out.append((.m, 1))
                case "f", "v": out.append((.f, 1))
                case "l", "t", "d", "n": out.append((.l, 0.8))
                case "w", "q": out.append((.u, 1))
                case "r": out.append((.u, 0.6))
                case "o": out.append((.o, 2))
                case "u": out.append((c.count > 2 && !isLast ? .a : .u, 1.6))
                case "a": out.append((.a, 2))
                case "e": if !(isLast && c.count > 2) { out.append((.e, 1.6)) }
                case "i", "y": out.append((.e, 1.6))
                case "h": out.append((.a, 0.4))
                default: if c[i].isASCII { out.append((.e, 0.7)) } else { out.append((.a, 1.5)) }
                }
                i += 1
            }
        }
        return out.map { (mouth: $0.0, weight: $0.1) }
    }
}

extension AnimLayer {
    /// Mouth shape showing at a frame, if this layer has a mouth chart.
    func mouth(of e: Exposure) -> Mouth? { mouths?.first { $0.value == e.drawing }.flatMap { Mouth(rawValue: $0.key) } }

    /// The chart's drawing for a shape, or the closest stand-in when that shape hasn't been drawn.
    func mouthDrawing(_ m: Mouth) -> UUID? {
        guard let chart = mouths else { return nil }
        let order: [Mouth]
        switch m {
        case .rest: order = [.rest, .m]
        case .m: order = [.m, .rest]
        case .a: order = [.a, .o, .e]
        case .e: order = [.e, .l, .a]
        case .o: order = [.o, .u, .a]
        case .u: order = [.u, .o, .a]
        case .f: order = [.f, .m, .rest]
        case .l: order = [.l, .e, .a]
        }
        return (order + Mouth.allCases).lazy.compactMap { chart[$0.rawValue] }.first
    }

    /// Replaces everything between two frames with mouth shapes from the chart.
    mutating func setMouths(_ marks: [MouthMark], from: Int, to end: Int) {
        guard mouths != nil, end > from else { return }
        clear(from: from, to: end)
        for (i, m) in marks.enumerated() {
            guard let d = mouthDrawing(m.mouth) else { continue }
            let stop = i + 1 < marks.count ? marks[i + 1].frame : end
            if stop > m.frame { exposures.append(Exposure(drawing: d, start: m.frame, length: stop - m.frame)) }
        }
        exposures.sort { $0.start < $1.start }
    }

    /// Changes the shape from the playhead to wherever the current one would have ended.
    mutating func setMouth(_ m: Mouth, at frame: Int, defaultLength: Int) {
        guard mouthDrawing(m) != nil else { return }
        let end = exposure(at: frame)?.end ?? min(frame + max(1, defaultLength), exposures.first { $0.start > frame }?.start ?? .max)
        setMouths([MouthMark(frame: frame, mouth: m)], from: frame, to: end)
        // Join on to a neighbor showing the same shape.
        if let i = exposures.firstIndex(where: { $0.start == frame }), i > 0, exposures[i - 1].end == frame, exposures[i - 1].drawing == exposures[i].drawing {
            exposures[i - 1].length += exposures[i].length
            exposures.remove(at: i)
        }
    }

    /// Empties a range without moving anything else.
    mutating func clear(from: Int, to end: Int) {
        var out: [Exposure] = []
        for e in exposures {
            if e.end <= from || e.start >= end { out.append(e); continue }
            if e.start < from { var a = e; a.length = from - e.start; out.append(a) }
            if e.end > end { out.append(Exposure(id: e.start < from ? UUID() : e.id, drawing: e.drawing, start: end, length: e.end - end)) }
        }
        exposures = out
    }
}

/// A simple starter mouth for each shape, ready to be redrawn or restyled.
enum MouthArt {
    private static let cavity = UUID(uuidString: "B0000000-0000-4000-8000-000000000001")!
    private static let teeth = UUID(uuidString: "B0000000-0000-4000-8000-000000000002")!
    private static let tongue = UUID(uuidString: "B0000000-0000-4000-8000-000000000003")!

    static func make(_ mouth: Mouth, x: Double, y: Double, size s: Double) -> VectorArt {
        let ink = RGBA(r: 0.13, g: 0.10, b: 0.12), dark = RGBA(r: 0.36, g: 0.10, b: 0.14), pink = RGBA(r: 0.86, g: 0.42, b: 0.43), white = RGBA(r: 0.98, g: 0.97, b: 0.94)
        /// A loop with separate heights above and below the corners.
        func loop(_ id: UUID, _ w: Double, up: Double, down: Double, cy: Double = 0, round: Double = 0.6, fill: RGBA, line: Double) -> VShape {
            let hw = w * s / 2, u = up * s, d = down * s, cy = y + cy * s, k = hw * round
            return VShape(id: id, nodes: [
                VNode(x: x - hw, y: cy, inX: 0, inY: d * 0.5, outX: 0, outY: -u * 0.5, isCorner: true),
                VNode(x: x, y: cy - u, inX: -k, outX: k),
                VNode(x: x + hw, y: cy, inX: 0, inY: -u * 0.5, outX: 0, outY: d * 0.5, isCorner: true),
                VNode(x: x, y: cy + d, inX: k, outX: -k),
            ], isClosed: true, stroke: line > 0 ? ink : nil, width: line * s, fill: VFill(color: fill))
        }
        func curve(_ w: Double, sag: Double) -> VShape {
            VShape(id: cavity, nodes: [VNode(x: x - w * s / 2, y: y, outX: w * s * 0.25, outY: sag * s), VNode(x: x + w * s / 2, y: y, inX: -w * s * 0.25, inY: sag * s)], stroke: ink, width: 0.045 * s)
        }
        let line = 0.045
        switch mouth {
        case .rest: return VectorArt(shapes: [curve(0.72, sag: 0.10)])
        case .m: return VectorArt(shapes: [curve(0.62, sag: 0.0)])
        case .a: return VectorArt(shapes: [loop(cavity, 0.78, up: 0.20, down: 0.42, fill: dark, line: line), loop(teeth, 0.56, up: 0.115, down: 0.0, cy: -0.05, fill: white, line: 0),
                                            loop(tongue, 0.44, up: 0.10, down: 0.09, cy: 0.27, fill: pink, line: 0)])
        case .e: return VectorArt(shapes: [loop(cavity, 0.92, up: 0.13, down: 0.17, round: 0.75, fill: dark, line: line), loop(teeth, 0.74, up: 0.085, down: 0.015, cy: -0.015, round: 0.75, fill: white, line: 0),
                                            loop(tongue, 0.46, up: 0.035, down: 0.045, cy: 0.09, fill: pink, line: 0)])
        case .o: return VectorArt(shapes: [loop(cavity, 0.46, up: 0.25, down: 0.27, fill: dark, line: line), loop(tongue, 0.26, up: 0.06, down: 0.06, cy: 0.17, fill: pink, line: 0)])
        case .u: return VectorArt(shapes: [loop(cavity, 0.27, up: 0.14, down: 0.15, fill: dark, line: line * 1.5)])
        case .f: return VectorArt(shapes: [loop(cavity, 0.66, up: 0.11, down: 0.07, round: 0.7, fill: dark, line: line), loop(teeth, 0.5, up: 0.06, down: 0.055, cy: -0.005, round: 0.8, fill: white, line: 0)])
        case .l: return VectorArt(shapes: [loop(cavity, 0.70, up: 0.17, down: 0.24, fill: dark, line: line), loop(teeth, 0.50, up: 0.10, down: 0.0, cy: -0.045, fill: white, line: 0),
                                            loop(tongue, 0.30, up: 0.16, down: 0.12, cy: 0.09, fill: pink, line: 0)])
        }
    }
}
