import SwiftUI

/// One open film: its list of scenes, and the scene being worked on.
@MainActor
@Observable
final class FilmModel {
    private(set) var film: Film
    private(set) var studio: StudioModel
    var showsStoryboard = false
    var problem: String?
    /// Goes up when scene pictures on disk change.
    private(set) var pictures = 0
    private(set) var isLoadingMusic = false

    @ObservationIgnored let store: ProjectStore
    @ObservationIgnored private var past: [[SceneEntry]] = []
    @ObservationIgnored private var future: [[SceneEntry]] = []
    @ObservationIgnored private var thumbnails: [UUID: (version: Int, image: UIImage?)] = [:]
    /// Typing in one box is one undo step.
    @ObservationIgnored private var lastEdit: String?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    private(set) var canUndo = false
    private(set) var canRedo = false

    init(_ id: UUID, store: ProjectStore) throws {
        self.store = store
        let (film, opened, warning) = try Self.openFilm(id, store)
        self.film = film
        studio = opened
        watch()
        if let warning { studio.show(warning) }
        lastVersion = store.versions(of: id).first?.date ?? .distantPast
        // Undo doesn't reach back past opening the film, so this is a good moment to keep a copy.
        keepVersion(every: 10)
    }

    private static func openFilm(_ id: UUID, _ store: ProjectStore) throws -> (Film, StudioModel, String?) {
        let (film, isRecovered) = try store.loadFilm(id)
        // Nothing can undo yet, so this is the moment to clear out what was deleted.
        if !isRecovered { store.removeUnusedScenes(film) }
        var opened: StudioModel?, failure: Error?
        // One damaged scene must not lock away the others.
        for scene in film.scenes where opened == nil {
            do { opened = try load(scene.id, film, store) } catch { failure = failure ?? error }
        }
        guard let opened else { throw failure ?? ProjectStore.StoreError.unreadable(film.name) }
        return (film, opened, failure?.localizedDescription ?? (isRecovered ? "The scene list was damaged, so it was rebuilt. Check the order of your scenes." : nil))
    }

    // MARK: Versions

    @ObservationIgnored private var lastVersion = Date.distantPast

    /// Keeps a copy if the film changed and it has been a while.
    private func keepVersion(every minutes: Double) {
        guard film.modified > lastVersion, Date().timeIntervalSince(lastVersion) > minutes * 60 else { return }
        // Failing here must not get in the way of drawing; it is tried again later.
        if (try? store.saveVersion(of: film.id)) != nil { lastVersion = Date() }
    }

    func saveVersion(_ name: String) {
        guard settle() else { return }
        do { lastVersion = try store.saveVersion(of: film.id, name: name).date } catch { problem = "The version could not be saved: \(error.localizedDescription)" }
    }

    func copyVersion(_ v: FilmVersion) {
        do {
            try store.copyVersion(v, of: film.id)
            studio.show("The copy is in your gallery.")
        } catch { problem = error.localizedDescription }
    }

    func restore(_ v: FilmVersion) {
        guard settle() else { return }
        do {
            try store.restoreVersion(v.id, of: film.id)
            let (old, opened, warning) = try Self.openFilm(film.id, store)
            studio.onSave = nil
            studio.soundPlayer.shutDown()
            film = old
            studio = opened
            watch()
            (past, future, lastEdit, canUndo, canRedo) = ([], [], nil, false, false)
            pictures += 1
            studio.show(warning ?? "Back to \(v.date.formatted(date: .abbreviated, time: .shortened)).")
        } catch { say("Could not go back: \(error.localizedDescription)") }
    }

    private static func load(_ scene: UUID, _ film: Film, _ store: ProjectStore, palette: [LinkedColor]? = nil) throws -> StudioModel {
        let place = store.sceneStore(scene, in: film.id)
        var loaded = try place.load(scene, codecTag: LZ4Codec().tag)
        // Keep every file when the backup was used: the damaged save may have needed them.
        if !loaded.usedBackup { place.removeUnusedDrawings(loaded.document) }
        loaded.document.name = film.name
        loaded.document.fps = film.fps
        // Every scene shares the list of colors, but one changed in a single scene stays changed only there.
        if let palette { let own = loaded.document.palette ?? []; loaded.document.palette = palette.map { c in own.first { $0.id == c.id } ?? c }; if palette.isEmpty { loaded.document.palette = nil } }
        return try StudioModel(loaded: loaded, store: place)
    }

    private func watch() {
        studio.onSave = { [weak self] in self?.sceneSaved() }
        linkScenes()
    }

    /// Lets the open scene change a color in the others.
    private func linkScenes() {
        let ids = film.scenes.map(\.id).filter { $0 != current }, store = store, id = film.id
        studio.otherScenes = OtherScenes(count: ids.count, prepare: { [weak self] in
            guard let self, settle() else { return false }
            do { lastVersion = try store.saveVersion(of: film.id, name: "Before changing a color").date; return true } catch { return false }
        }, recolor: { entry, to, palette, report in
            var changed = 0
            for (n, scene) in ids.enumerated() {
                changed += try Self.recolor(scene, in: id, store, entry.color, to, palette)
                report(Double(n + 1) / Double(ids.count))
            }
            return changed
        }, finished: { [weak self] in self?.pictures += 1 })
    }

    /// Changes a color in a scene that isn't open.
    nonisolated private static func recolor(_ scene: UUID, in film: UUID, _ store: ProjectStore, _ from: RGBA, _ to: RGBA, _ palette: [LinkedColor]) throws -> Int {
        try Task.checkCancellation()
        let place = store.sceneStore(scene, in: film), codec = LZ4Codec()
        let loaded = try place.load(scene, codecTag: codec.tag)
        var doc = loaded.document
        let drawings = doc.coloredDrawings
        let made = try StudioModel.recolored(loaded.tiles.filter { drawings.contains($0.key) }.map { ($0.key, $0.value) }, doc.width, doc.height, codec, from, to) { _ in }
        var ids: [UUID: UUID] = [:], tiles: [UUID: TileMap] = [:], arts: [UUID: VectorArt] = [:]
        for (old, map) in made { let new = UUID(); ids[old] = new; tiles[new] = map }
        for d in drawings { if let art = doc.vectors[d], let new = Recolor.apply(art, from: from, to: to) { arts[d] = new } }
        doc.replaceDrawings(ids)
        doc.palette = palette
        doc.modified = Date()
        try place.save(doc, changed: tiles, vectors: arts, codecTag: codec.tag, thumbnail: recolored(place.thumbnailURL(scene), from, to))
        return ids.count + arts.count
    }

    /// The scene's picture, recolored the same way, so the storyboard is right at once.
    nonisolated private static func recolored(_ thumbnail: URL, _ from: RGBA, _ to: RGBA) -> Data? {
        guard let image = UIImage(contentsOfFile: thumbnail.path)?.cgImage else { return nil }
        let w = image.width, h = image.height, codec = RawCodec()
        var map = Bitmap(width: w, height: h)
        map.px.withUnsafeMutableBytes { p in
            let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: PixelImage.space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            c?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        guard let new = Recolor.apply(map.tiles(codec: codec), width: w, height: h, codec: codec, from: from, to: to) else { return nil }
        return PixelImage.make(Data(Bitmap(new, width: w, height: h, codec: codec).px), width: w, height: h).flatMap { UIImage(cgImage: $0).pngData() }
    }

    var current: UUID { studio.document.id }
    var currentIndex: Int { film.index(of: current) ?? 0 }
    var hasManyScenes: Bool { film.scenes.count > 1 }

    /// The open scene decides the film's name and speed, which every scene shares.
    private func sceneSaved() {
        film.name = studio.document.name
        film.fps = studio.document.fps
        film.modified = Date()
        if let i = film.index(of: current) { film.scenes[i].frames = studio.document.filmFrames }
        pictures += 1
        if save() { keepVersion(every: 20) }
    }

    // MARK: Moving between scenes

    /// Finishes whatever is in progress and saves. False if something could not be saved.
    @discardableResult
    func settle() -> Bool {
        studio.finishRecording()
        studio.stop()
        studio.finishSelection()
        studio.finishPen()
        studio.saveNow()
        return studio.saveState == .saved && save()
    }

    func showStoryboard() {
        settle()
        showsStoryboard = true
    }

    @discardableResult
    func open(_ scene: UUID) -> Bool {
        guard scene != current else { return true }
        guard settle() else { return false }
        do {
            let next = try Self.load(scene, film, store, palette: studio.document.palette ?? [])
            next.color = studio.color
            (next.loops, next.speed, next.copiedEffects, next.showsEffects) = (studio.loops, studio.speed, studio.copiedEffects, studio.showsEffects)
            studio.onSave = nil
            studio.soundPlayer.shutDown()
            studio = next
            watch()
            return true
        } catch {
            say(error.localizedDescription)
            return false
        }
    }

    func step(by delta: Int) {
        guard film.scenes.indices.contains(currentIndex + delta) else { return }
        open(film.scenes[currentIndex + delta].id)
    }

    private func say(_ text: String) { if showsStoryboard { problem = text } else { studio.show(text) } }

    func close() -> Bool {
        guard settle() else { return false }
        studio.soundPlayer.shutDown()
        return true
    }

    // MARK: The list

    private func edit(_ key: String? = nil, _ change: (inout [SceneEntry]) -> Void) {
        var list = film.scenes
        change(&list)
        guard list != film.scenes else { return }
        if key == nil || key != lastEdit { past.append(film.scenes) }
        if past.count > 100 { past.removeFirst() }
        lastEdit = key
        future = []
        film.scenes = list
        listChanged()
    }

    func editScene(_ id: UUID, _ key: String, _ change: (inout SceneEntry) -> Void) {
        edit("\(key) \(id)") { list in if let i = list.firstIndex(where: { $0.id == id }) { change(&list[i]) } }
    }

    private func listChanged() {
        linkScenes()
        canUndo = !past.isEmpty
        canRedo = !future.isEmpty
        film.modified = Date()
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { self?.save() }
        }
    }

    func undo() {
        guard let list = past.last, let ready = revisit(list) else { return }
        past.removeLast()
        future.append(film.scenes)
        adopt(ready)
    }

    func redo() {
        guard let list = future.last, let ready = revisit(list) else { return }
        future.removeLast()
        past.append(film.scenes)
        adopt(ready)
    }

    private func adopt(_ list: [SceneEntry]) {
        lastEdit = nil
        film.scenes = list
        listChanged()
    }

    /// Gets an earlier list ready to use again, or nil if the open scene can't be left.
    private func revisit(_ old: [SceneEntry]) -> [SceneEntry]? {
        var list = old
        // Scenes may have been drawn on since, so their lengths are not part of what's undone.
        for i in list.indices {
            if let d = store.sceneStore(list[i].id, in: film.id).document(list[i].id) { list[i].frames = d.filmFrames }
        }
        if !list.contains(where: { $0.id == current }), let other = list.first, !open(other.id) { return nil }
        return list
    }

    /// Adds an empty scene with the same page and speed.
    func addScene(after id: UUID? = nil, opens: Bool) {
        let like = studio.document
        var doc = AnimDocument.new(name: film.name, width: like.width, height: like.height, fps: film.fps)
        doc.background = like.background
        doc.transparentBackground = like.transparentBackground
        doc.palette = like.palette
        do {
            try store.sceneStore(doc.id, in: film.id).save(doc, changed: [:], codecTag: LZ4Codec().tag)
            insert(SceneEntry(id: doc.id, name: film.nextName, frames: doc.filmFrames), after: id)
            if opens { open(doc.id) }
        } catch { say(error.localizedDescription) }
    }

    func duplicateScene(_ id: UUID) {
        guard settle(), let i = film.index(of: id) else { return }
        do {
            var copy = film.scenes[i]
            copy.id = try store.copyScene(id, in: film.id)
            copy.name += " copy"
            insert(copy, after: id)
        } catch { say(error.localizedDescription) }
    }

    private func insert(_ s: SceneEntry, after id: UUID?) {
        edit { list in
            let i = id.flatMap { id in list.firstIndex { $0.id == id } } ?? list.count - 1
            list.insert(s, at: i + 1)
        }
    }

    func deleteScene(_ id: UUID) {
        guard hasManyScenes, let i = film.index(of: id) else { say("A film needs at least one scene."); return }
        if id == current, !open(film.scenes[i > 0 ? i - 1 : 1].id) { return }
        edit { $0.removeAll { $0.id == id } }
    }

    func moveScene(_ id: UUID, by delta: Int) {
        guard let i = film.index(of: id), film.scenes.indices.contains(i + delta) else { return }
        edit { $0.swapAt(i, i + delta) }
    }

    /// Drops one scene where another one is.
    func moveScene(_ id: UUID, onto other: UUID) {
        guard id != other, let from = film.index(of: id), let to = film.index(of: other) else { return }
        edit { $0.insert($0.remove(at: from), at: to) }
    }

    @discardableResult
    func save() -> Bool {
        saveTask?.cancel()
        do { try store.saveFilm(film); return true } catch { say("Could not save: \(error.localizedDescription)"); return false }
    }

    func thumbnail(_ scene: UUID) -> UIImage? {
        // Reading `pictures` redraws the board after a save; the picture is only read again then.
        if let kept = thumbnails[scene], kept.version == pictures { return kept.image }
        let image = UIImage(contentsOfFile: store.sceneStore(scene, in: film.id).thumbnailURL(scene).path)
        thumbnails[scene] = (pictures, image)
        return image
    }

    // MARK: Music

    func setMusic(_ url: URL) async {
        isLoadingMusic = true
        defer { isLoadingMusic = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let sound = try await Task.detached(priority: .userInitiated) { try SoundReader.read(url) }.value
            let file = try store.addMusic(url, to: film.id)
            film.music = FilmMusic(name: url.deletingPathExtension().lastPathComponent, file: file, duration: sound.duration)
            listChanged()
        } catch { say(error.localizedDescription) }
    }

    func editMusic(_ change: (inout FilmMusic?) -> Void) {
        change(&film.music)
        listChanged()
    }
}
