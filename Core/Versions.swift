import Foundation

/// A film as it was at some moment.
struct FilmVersion: Codable, Hashable, Identifiable {
    var id = UUID()
    /// Nil for versions kept automatically.
    var name: String?
    var date = Date()
    var scenes: Int
    var seconds: Double
}

/// Versions are whole copies of the film's folder. iPadOS shares unchanged files between
/// copies, so a version only takes up space for what was redrawn since.
extension ProjectStore {
    static let automaticVersions = 12

    private func shelf(_ film: UUID) -> URL { root.appendingPathComponent("Versions", isDirectory: true).appendingPathComponent(film.uuidString, isDirectory: true) }
    private func place(_ v: UUID, _ film: UUID) -> URL { shelf(film).appendingPathComponent(v.uuidString, isDirectory: true) }
    /// The version's folder works as a small store of its own.
    func versionStore(_ v: UUID, of film: UUID) -> ProjectStore { ProjectStore(root: place(v, film)) }

    @discardableResult
    func saveVersion(of film: UUID, name: String? = nil) throws -> FilmVersion {
        let fm = FileManager.default, info = try loadFilm(film).film
        let v = FilmVersion(name: name, scenes: info.scenes.count, seconds: Double(FilmPlan(info).total) / Double(max(1, info.fps)))
        // Built under another name first, so a half-made copy is never mistaken for a version.
        let draft = shelf(film).appendingPathComponent("draft", isDirectory: true)
        try? fm.removeItem(at: draft)
        try fm.createDirectory(at: draft, withIntermediateDirectories: true)
        try fm.copyItem(at: folder(film), to: ProjectStore(root: draft).folder(film))
        let e = JSONEncoder()
        try e.encode(v).write(to: draft.appendingPathComponent("version.json"), options: .atomic)
        try fm.moveItem(at: draft, to: place(v.id, film))
        for old in versions(of: film).filter({ $0.name == nil }).dropFirst(Self.automaticVersions) { deleteVersion(old.id, of: film) }
        return v
    }

    /// Newest first.
    func versions(of film: UUID) -> [FilmVersion] {
        let items = (try? FileManager.default.contentsOfDirectory(at: shelf(film), includingPropertiesForKeys: nil)) ?? []
        return items.filter { $0.lastPathComponent != "draft" }
            .compactMap { (try? Data(contentsOf: $0.appendingPathComponent("version.json"))).flatMap { try? JSONDecoder().decode(FilmVersion.self, from: $0) } }
            .sorted { $0.date > $1.date }
    }

    func deleteVersion(_ v: UUID, of film: UUID) { try? FileManager.default.removeItem(at: place(v, film)) }

    /// Puts a film back as it was. What it was just before becomes a version too, so this can be undone.
    func restoreVersion(_ v: UUID, of film: UUID) throws {
        let fm = FileManager.default, saved = versionStore(v, of: film)
        _ = try saved.loadFilm(film)
        try saveVersion(of: film, name: "Before going back")
        let ready = shelf(film).appendingPathComponent("draft", isDirectory: true), aside = shelf(film).appendingPathComponent("aside", isDirectory: true)
        for u in [ready, aside] { try? fm.removeItem(at: u) }
        try fm.copyItem(at: saved.folder(film), to: ready)
        try fm.moveItem(at: folder(film), to: aside)
        do { try fm.moveItem(at: ready, to: folder(film)) } catch {
            try? fm.moveItem(at: aside, to: folder(film))
            throw error
        }
        try? fm.removeItem(at: aside)
    }

    /// Adds a version to the gallery as a film of its own.
    @discardableResult
    func copyVersion(_ v: FilmVersion, of film: UUID) throws -> UUID {
        let saved = versionStore(v.id, of: film)
        let copy = try saved.duplicateFilm(film)
        try FileManager.default.moveItem(at: saved.folder(copy), to: folder(copy))
        return copy
    }

    func deleteFilm(_ id: UUID) throws {
        try delete(id)
        try? FileManager.default.removeItem(at: shelf(id))
    }
}
