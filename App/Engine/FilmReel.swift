import CoreGraphics
import Foundation

/// Draws any frame of the whole film, keeping only the scenes on screen in memory.
@MainActor
final class FilmReel {
    private struct Scene { var document: AnimDocument; var renderer: Renderer }

    let film: Film
    let plan: FilmPlan
    /// Size of the finished picture, taken from the first scene. Others are fitted inside it.
    let width: Int
    let height: Int
    private let store: ProjectStore
    private var scenes: [UUID: Scene] = [:]
    private var loading: [UUID: Task<ProjectStore.Loaded, Error>] = [:]
    /// Long holds show the same picture for many frames.
    private var last: (id: UUID, frame: Int, transparent: Bool, image: CGImage)?

    init(_ film: Film, store: ProjectStore) throws {
        guard let first = store.sceneStore(film.scenes[0].id, in: film.id).document(film.scenes[0].id) else { throw ProjectStore.StoreError.unreadable(film.scenes[0].name) }
        self.film = film
        self.store = store
        plan = FilmPlan(film)
        width = first.outputWidth
        height = first.outputHeight
    }

    private func fetch(_ id: UUID) -> Task<ProjectStore.Loaded, Error> {
        if let t = loading[id] { return t }
        let place = store.sceneStore(id, in: film.id), tag = LZ4Codec().tag
        let t = Task.detached(priority: .userInitiated) { try place.load(id, codecTag: tag) }
        loading[id] = t
        return t
    }

    /// Makes sure the scenes at a frame are ready, and starts reading the one after.
    func prepare(_ frame: Int) async throws {
        let m = plan.moment(at: frame)
        let needed = [m.part, m.next].compactMap { $0 }
        let after = (needed.max() ?? 0) + 1
        for i in needed where scenes[plan.parts[i].id] == nil {
            let id = plan.parts[i].id
            let loaded = try await fetch(id).value
            loading[id] = nil
            var doc = loaded.document.withoutGuides
            doc.fps = film.fps
            if scenes[id] == nil { scenes[id] = Scene(document: doc, renderer: try Renderer(width: doc.width, height: doc.height, tiles: loaded.tiles)) }
        }
        let keep = Set((needed + [after]).filter { plan.parts.indices.contains($0) }.map { plan.parts[$0].id })
        for id in scenes.keys where !keep.contains(id) { scenes[id] = nil }
        for id in loading.keys where !keep.contains(id) { loading[id] = nil }
        if plan.parts.indices.contains(after) {
            let p = plan.parts[after]
            // A few seconds ahead is plenty.
            if scenes[p.id] == nil, p.start - frame < film.fps * 4 { _ = fetch(p.id) }
        }
    }

    private func picture(_ part: Int, _ frame: Int, _ transparent: Bool) throws -> CGImage {
        let id = plan.parts[part].id
        if let last, last.id == id, last.frame == frame, last.transparent == transparent { return last.image }
        guard let s = scenes[id] else { throw ExportError.failed("“\(film.scenes[part].name)” is not ready.") }
        var doc = s.document
        doc.transparentBackground = transparent
        guard let image = s.renderer.image(doc, frame: frame) else { throw ExportError.failed("“\(film.scenes[part].name)” could not be rendered.") }
        last = (id, frame, transparent, image)
        return image
    }

    /// Call `prepare` first.
    func image(_ frame: Int, transparent: Bool) throws -> CGImage {
        let m = plan.moment(at: frame)
        let a = try picture(m.part, m.frame, transparent)
        if m.kind == nil || (m.next == nil && m.amount == 0), a.width == width, a.height == height { return a }
        let b = try m.next.map { try picture($0, m.nextFrame, transparent) }
        guard let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: PixelImage.space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ExportError.failed("Not enough memory to join the scenes.") }
        c.interpolationQuality = .high
        let w = CGFloat(width), h = CGFloat(height), t = CGFloat(m.amount), page = CGRect(x: 0, y: 0, width: w, height: h)
        func draw(_ image: CGImage, x: CGFloat = 0, clip: CGRect? = nil, alpha: CGFloat = 1, adds: Bool = false) {
            c.saveGState()
            if let clip { c.clip(to: clip) }
            c.setAlpha(alpha)
            if adds { c.setBlendMode(.plusLighter) }
            let k = min(w / CGFloat(image.width), h / CGFloat(image.height)), iw = CGFloat(image.width) * k, ih = CGFloat(image.height) * k
            c.draw(image, in: CGRect(x: x + (w - iw) / 2, y: (h - ih) / 2, width: iw, height: ih))
            c.restoreGState()
        }
        // Scenes of another shape get black bars, unless the background is see-through.
        if !transparent { c.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)); c.fill(page) }
        guard let b, let kind = m.kind else {
            draw(a)
            if let kind = m.kind {
                let v: CGFloat = kind == .fadeWhite ? 1 : 0
                c.setFillColor(CGColor(srgbRed: v, green: v, blue: v, alpha: t))
                c.fill(page)
            }
            return try finished(c)
        }
        switch kind {
        case .wipeLeft:
            draw(a)
            if transparent { c.clear(CGRect(x: w * (1 - t), y: 0, width: w * t, height: h)) }
            draw(b, clip: CGRect(x: w * (1 - t), y: 0, width: w * t, height: h))
        case .wipeRight:
            draw(a)
            if transparent { c.clear(CGRect(x: 0, y: 0, width: w * t, height: h)) }
            draw(b, clip: CGRect(x: 0, y: 0, width: w * t, height: h))
        case .push:
            draw(a, x: -w * t)
            draw(b, x: w * (1 - t))
        default:
            // Adding the two shares keeps see-through areas right as well as solid ones.
            draw(a, alpha: 1 - t, adds: true)
            draw(b, alpha: t, adds: true)
        }
        return try finished(c)
    }

    private func finished(_ c: CGContext) throws -> CGImage {
        guard let i = c.makeImage() else { throw ExportError.failed("Not enough memory to join the scenes.") }
        return i
    }

    /// The whole film's sound, or nil if there is none.
    func sound() async throws -> (left: [Float], right: [Float])? {
        let film = film, plan = plan, store = store
        return try await Task.detached(priority: .userInitiated) {
            var mix = FilmMix(frames: plan.total, fps: film.fps), any = false
            for part in plan.parts {
                try Task.checkCancellation()
                let place = store.sceneStore(part.id, in: film.id)
                guard let doc = place.document(part.id) else { continue }
                let tracks = doc.audioTracks.filter { !$0.isMuted && !$0.clips.isEmpty }
                guard !tracks.isEmpty else { continue }
                var sounds: [String: Sound] = [:]
                for file in Set(tracks.flatMap { $0.clips.map(\.file) }) { sounds[file] = try? SoundReader.read(place.audioURL(part.id, file)) }
                mix.add(tracks, sounds: sounds, part: part)
                any = true
            }
            if let music = film.music, let s = try? SoundReader.read(store.musicURL(film.id, music.file)) { mix.add(music, s); any = true }
            guard any else { return nil }
            mix.finish()
            return (mix.left, mix.right)
        }.value
    }
}
