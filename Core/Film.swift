import Foundation

/// How one scene gives way to the next.
struct SceneChange: Codable, Hashable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case dissolve, fadeBlack, fadeWhite, wipeLeft, wipeRight, push
        var id: String { rawValue }
        var title: String {
            switch self {
            case .dissolve: return "Dissolve"
            case .fadeBlack: return "Fade Through Black"
            case .fadeWhite: return "Fade Through White"
            case .wipeLeft: return "Wipe Left"
            case .wipeRight: return "Wipe Right"
            case .push: return "Push"
            }
        }
        /// Fades show one scene at a time; the others show both at once, so the scenes overlap.
        var overlaps: Bool { self != .fadeBlack && self != .fadeWhite }
    }
    var kind: Kind
    var frames: Int
}

/// One scene in a film. Its artwork is a document of its own with the same id.
struct SceneEntry: Codable, Hashable, Identifiable {
    var id: UUID
    var name: String
    /// Length as drawn, noted whenever the scene is saved.
    var frames: Int
    /// Set to hold the last picture longer, or to cut away sooner.
    var length: Int?
    var action = ""
    var dialogue = ""
    var notes = ""
    /// Nil is a plain cut. On the last scene, a fade closes the film.
    var change: SceneChange?

    var playedFrames: Int { max(1, length ?? frames) }
}

/// One piece of music under the whole film.
struct FilmMusic: Codable, Hashable {
    var name: String
    var file: String
    var duration: Double
    var volume = 0.8
    var fadesOut = true
}

/// The order of scenes, kept beside the first scene's artwork.
struct Film: Codable, Hashable, Identifiable {
    var version = 1
    /// Same as the folder, which is also the first scene the film was made with.
    var id: UUID
    var name: String
    var fps: Int
    var scenes: [SceneEntry]
    var music: FilmMusic?
    var modified = Date()

    /// Films from before scenes existed have one.
    init(_ doc: AnimDocument) {
        (id, name, fps, modified) = (doc.id, doc.name, doc.fps, doc.modified)
        scenes = [SceneEntry(id: doc.id, name: "Scene 1", frames: doc.filmFrames)]
    }

    func index(of scene: UUID) -> Int? { scenes.firstIndex { $0.id == scene } }

    /// "Scene 4" when 1 to 3 are taken.
    var nextName: String {
        var n = scenes.count + 1
        while scenes.contains(where: { $0.name == "Scene \(n)" }) { n += 1 }
        return "Scene \(n)"
    }
}

/// Where every scene falls in the finished film.
struct FilmPlan {
    struct Part: Equatable {
        var id: UUID
        var start: Int
        var count: Int
        var drawn: Int
        /// Frames spent arriving and leaving, for picture and sound.
        var into = 0
        var out = 0
    }
    struct Moment: Equatable {
        var part: Int
        var frame: Int
        /// The scene coming in, while two are on screen.
        var next: Int?
        var nextFrame = 0
        var kind: SceneChange.Kind?
        /// 0 is all the first scene; 1 is all the second, or all black or white.
        var amount = 0.0
    }

    private(set) var parts: [Part] = []
    private var kinds: [SceneChange.Kind?] = []
    var total: Int { parts.last.map { $0.start + $0.count } ?? 0 }

    init(_ film: Film) {
        var start = 0
        for (i, s) in film.scenes.enumerated() {
            var p = Part(id: s.id, start: start, count: s.playedFrames, drawn: max(1, s.frames))
            let isLast = i == film.scenes.count - 1
            // Half of each scene at most, so changes on both sides never run into each other.
            if let c = film.scenes[max(0, i - 1)].change, i > 0 { p.into = Self.span(c, p.count, film.scenes[i - 1].playedFrames) }
            var kind = s.change?.kind
            if let c = s.change {
                if isLast { if c.kind.overlaps { kind = nil } else { p.out = min(c.frames, p.count / 2) } } else { p.out = Self.span(c, p.count, film.scenes[i + 1].playedFrames) }
            }
            if p.out == 0 { kind = nil }
            parts.append(p)
            kinds.append(kind)
            start += p.count - (kind?.overlaps == true ? p.out : 0)
        }
    }

    private static func span(_ c: SceneChange, _ a: Int, _ b: Int) -> Int {
        // A fade spends half its time on each side.
        let wanted = c.kind.overlaps ? c.frames : (c.frames + 1) / 2
        return max(0, min(wanted, a / 2, b / 2))
    }

    func moment(at frame: Int) -> Moment {
        let f = min(max(0, frame), max(0, total - 1))
        let i = parts.lastIndex { $0.start <= f } ?? 0
        let p = parts[i], local = f - p.start
        func held(_ q: Part, _ n: Int) -> Int { min(n, q.drawn - 1) }
        if i > 0, let kind = kinds[i - 1], local < p.into {
            if kind.overlaps {
                let a = parts[i - 1]
                return Moment(part: i - 1, frame: held(a, f - a.start), next: i, nextFrame: held(p, local), kind: kind, amount: Double(local + 1) / Double(p.into + 1))
            }
            return Moment(part: i, frame: held(p, local), kind: kind, amount: 1 - Double(local + 1) / Double(p.into))
        }
        if let kind = kinds[i], !kind.overlaps, p.count - local <= p.out {
            return Moment(part: i, frame: held(p, local), kind: kind, amount: Double(p.out - (p.count - local) + 1) / Double(p.out))
        }
        return Moment(part: i, frame: held(p, local))
    }
}

/// Lays the sound of every scene end to end.
struct FilmMix {
    private(set) var left: [Float]
    private(set) var right: [Float]
    let fps: Int

    init(frames: Int, fps: Int) {
        self.fps = fps
        left = [Float](repeating: 0, count: Self.sample(frames, fps))
        right = left
    }

    private static func sample(_ frame: Int, _ fps: Int) -> Int { Int((Double(frame) / Double(fps) * Sound.rate).rounded()) }

    mutating func add(_ tracks: [AudioTrack], sounds: [String: Sound], part: FilmPlan.Part) {
        let made = AudioMixer.mix(tracks, sounds: sounds, fps: fps, from: 0, duration: Double(part.count) / Double(fps))
        let at = Self.sample(part.start, fps), n = min(made.left.count, left.count - at)
        let into = Self.sample(part.into, fps), out = Self.sample(part.out, fps)
        guard n > 0 else { return }
        for i in 0..<n {
            var g: Float = 1
            if i < into { g = Float(i) / Float(into) }
            if n - i < out { g = min(g, Float(n - i) / Float(out)) }
            left[at + i] += made.left[i] * g
            right[at + i] += made.right[i] * g
        }
    }

    mutating func add(_ music: FilmMusic, _ sound: Sound) {
        let seconds = Double(left.count) / Sound.rate
        var clip = AudioClip(name: music.name, file: music.file, start: 0, duration: min(seconds, sound.duration), fileDuration: sound.duration)
        clip.volume = music.volume
        if music.fadesOut { clip.fadeOut = min(2, clip.duration / 3) }
        let made = AudioMixer.mix([AudioTrack(name: music.name, clips: [clip])], sounds: [music.file: sound], fps: fps, from: 0, duration: seconds)
        for i in 0..<min(left.count, made.left.count) { left[i] += made.left[i]; right[i] += made.right[i] }
    }

    /// Rounds off the peaks where scenes and music add up.
    mutating func finish() {
        for i in left.indices { left[i] = AudioMixer.limit(left[i]); right[i] = AudioMixer.limit(right[i]) }
    }
}

// MARK: - Storage

extension ProjectStore {
    struct FilmInfo: Identifiable {
        var id: UUID
        var name: String
        var fps: Int
        var seconds: Double
        var scenes: Int
        var background: RGBA
        var modified: Date
        var thumbnail: URL
    }

    private func filmFile(_ id: UUID) -> URL { folder(id).appendingPathComponent("film.json") }
    private func filmBackup(_ id: UUID) -> URL { folder(id).appendingPathComponent("film.backup.json") }
    private func scenesFolder(_ id: UUID) -> URL { folder(id).appendingPathComponent("scenes", isDirectory: true) }
    func musicURL(_ film: UUID, _ file: String) -> URL { folder(film).appendingPathComponent("music", isDirectory: true).appendingPathComponent(file) }

    /// The store that holds one scene. The first scene lives in the film's own folder.
    func sceneStore(_ scene: UUID, in film: UUID) -> ProjectStore { scene == film ? self : ProjectStore(root: scenesFolder(film)) }

    private func readFilm(_ id: UUID) -> (film: Film, isBackup: Bool)? {
        func read(_ u: URL) -> Film? { (try? Data(contentsOf: u)).flatMap { try? JSONDecoder().decode(Film.self, from: $0) }.flatMap { $0.scenes.isEmpty ? nil : $0 } }
        if let f = read(filmFile(id)) { return (f, false) }
        return read(filmBackup(id)).map { ($0, true) }
    }

    func saveFilm(_ film: Film) throws {
        try FileManager.default.createDirectory(at: folder(film.id), withIntermediateDirectories: true)
        if let old = readFilm(film.id), !old.isBackup, let d = try? Data(contentsOf: filmFile(film.id)) { try d.write(to: filmBackup(film.id), options: .atomic) }
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(film).write(to: filmFile(film.id), options: .atomic)
    }

    /// Reads the list of scenes. If the list itself is lost, it is rebuilt from the scenes on disk.
    func loadFilm(_ id: UUID) throws -> (film: Film, isRecovered: Bool) {
        let known = readFilm(id)
        var film: Film
        if let known { film = known.film } else {
            guard let doc = document(id) else { throw StoreError.unreadable(folder(id).lastPathComponent) }
            film = Film(doc)
            for d in ProjectStore(root: scenesFolder(id)).list().sorted(by: { $0.created < $1.created }) {
                film.scenes.append(SceneEntry(id: d.id, name: film.nextName, frames: d.filmFrames))
            }
        }
        film.id = id
        for i in film.scenes.indices {
            if let d = sceneStore(film.scenes[i].id, in: id).document(film.scenes[i].id) { film.scenes[i].frames = d.filmFrames }
        }
        return (film, known?.isBackup == true || (known == nil && film.scenes.count > 1))
    }

    /// Clears away scenes that were deleted. Only safe while nothing can undo.
    func removeUnusedScenes(_ film: Film) {
        let fm = FileManager.default, used = Set(film.scenes.map(\.id))
        for f in (try? fm.contentsOfDirectory(at: scenesFolder(film.id), includingPropertiesForKeys: nil)) ?? [] {
            if let id = UUID(uuidString: f.deletingPathExtension().lastPathComponent), !used.contains(id) { try? fm.removeItem(at: f) }
        }
        if !used.contains(film.id) {
            // The film lives in this folder, so only the deleted scene's artwork goes.
            for name in ["cels", "audio", "thumbnail.png"] { try? fm.removeItem(at: folder(film.id).appendingPathComponent(name)) }
        }
        for f in (try? fm.contentsOfDirectory(at: folder(film.id).appendingPathComponent("music"), includingPropertiesForKeys: nil)) ?? [] where f.lastPathComponent != film.music?.file {
            try? fm.removeItem(at: f)
        }
    }

    /// Copies one scene's artwork and sound. Returns the new scene's id.
    func copyScene(_ scene: UUID, in film: UUID) throws -> UUID {
        let from = sceneStore(scene, in: film)
        guard var doc = from.document(scene) else { throw StoreError.unreadable(scene.uuidString) }
        doc.id = UUID()
        doc.created = Date()
        let to = ProjectStore(root: scenesFolder(film)), fm = FileManager.default
        try fm.createDirectory(at: to.folder(doc.id), withIntermediateDirectories: true)
        for name in ["cels", "audio", "thumbnail.png"] {
            let source = from.folder(scene).appendingPathComponent(name)
            if fm.fileExists(atPath: source.path) { try fm.copyItem(at: source, to: to.folder(doc.id).appendingPathComponent(name)) }
        }
        try to.save(doc, changed: [:], codecTag: 0)
        return doc.id
    }

    func addMusic(_ source: URL, to film: UUID) throws -> String {
        let name = "\(UUID().uuidString).\(source.pathExtension.isEmpty ? "caf" : source.pathExtension.lowercased())"
        try FileManager.default.createDirectory(at: musicURL(film, name).deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: musicURL(film, name))
        return name
    }

    /// Every film for the gallery, newest first.
    func films() -> [FilmInfo] {
        let items = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return items.filter { $0.pathExtension == "animatrix" }.compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) }.compactMap { id in
            let doc = document(id)
            guard let film = readFilm(id)?.film ?? doc.map({ Film($0) }) else { return nil }
            let first = film.scenes[0].id
            return FilmInfo(id: id, name: film.name, fps: film.fps, seconds: Double(FilmPlan(film).total) / Double(max(1, film.fps)), scenes: film.scenes.count,
                            background: doc?.background ?? .white, modified: max(film.modified, doc?.modified ?? .distantPast), thumbnail: sceneStore(first, in: id).thumbnailURL(first))
        }.sorted { $0.modified > $1.modified }
    }

    func renameFilm(_ id: UUID, to name: String) throws {
        if var film = readFilm(id)?.film {
            film.name = name
            try saveFilm(film)
            if document(id) != nil { try rename(id, to: name) }
        } else { try rename(id, to: name) }
    }

    @discardableResult
    func duplicateFilm(_ id: UUID) throws -> UUID {
        let film = try loadFilm(id).film
        let copy: UUID
        if document(id) != nil { copy = try duplicate(id).id } else {
            copy = UUID()
            try FileManager.default.copyItem(at: folder(id), to: folder(copy))
        }
        var new = film
        new.id = copy
        new.name += " copy"
        new.modified = Date()
        for i in new.scenes.indices where new.scenes[i].id == id { new.scenes[i].id = copy }
        for u in [filmFile(copy), filmBackup(copy)] { try? FileManager.default.removeItem(at: u) }
        try saveFilm(new)
        return copy
    }
}
