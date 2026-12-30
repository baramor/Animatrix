import Foundation

/// Reads and writes projects as folders: one manifest plus one file per drawing.
struct ProjectStore {
    enum StoreError: LocalizedError {
        case unreadable(String)
        var errorDescription: String? {
            if case .unreadable(let name) = self { return "“\(name)” could not be opened. Its project file is damaged." }
            return nil
        }
    }

    struct Loaded {
        var document: AnimDocument
        var tiles: [UUID: TileMap]
        /// Drawings whose files were missing or damaged.
        var lostDrawings: Int
        var usedBackup: Bool
    }

    let root: URL
    private let fm = FileManager.default

    init(root: URL) { self.root = root }

    func folder(_ id: UUID) -> URL { root.appendingPathComponent("\(id.uuidString).animatrix", isDirectory: true) }
    private func manifest(_ f: URL) -> URL { f.appendingPathComponent("manifest.json") }
    private func backup(_ f: URL) -> URL { f.appendingPathComponent("manifest.backup.json") }
    private func cels(_ f: URL) -> URL { f.appendingPathComponent("cels", isDirectory: true) }
    private func cel(_ f: URL, _ id: UUID) -> URL { cels(f).appendingPathComponent("\(id.uuidString).cel") }
    private func vector(_ f: URL, _ id: UUID) -> URL { cels(f).appendingPathComponent("\(id.uuidString).vector") }
    private func audioFolder(_ f: URL) -> URL { f.appendingPathComponent("audio", isDirectory: true) }
    func audioURL(_ id: UUID, _ file: String) -> URL { audioFolder(folder(id)).appendingPathComponent(file) }

    /// Copies a sound into the project and returns its new file name.
    func addAudio(_ source: URL, to id: UUID) throws -> String {
        try fm.createDirectory(at: audioFolder(folder(id)), withIntermediateDirectories: true)
        let name = "\(UUID().uuidString).\(source.pathExtension.isEmpty ? "caf" : source.pathExtension.lowercased())"
        try fm.copyItem(at: source, to: audioURL(id, name))
        return name
    }
    func thumbnailURL(_ id: UUID) -> URL { folder(id).appendingPathComponent("thumbnail.png") }

    /// Writes changed drawings first and the manifest last, so an interrupted
    /// save always leaves a project that opens.
    func save(_ document: AnimDocument, changed: [UUID: TileMap], vectors: [UUID: VectorArt] = [:], codecTag: UInt8, thumbnail: Data? = nil) throws {
        let f = folder(document.id)
        try fm.createDirectory(at: cels(f), withIntermediateDirectories: true)
        for (id, tiles) in changed {
            try CelFile.encode(tiles, codecTag: codecTag).write(to: cel(f, id), options: .atomic)
        }
        for (id, art) in vectors { try JSONEncoder().encode(art).write(to: vector(f, id), options: .atomic) }
        if let old = try? Data(contentsOf: manifest(f)), Self.decode(old) != nil {
            try old.write(to: backup(f), options: .atomic)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(document).write(to: manifest(f), options: .atomic)
        if let thumbnail { try thumbnail.write(to: thumbnailURL(document.id), options: .atomic) }
    }

    private static func decode(_ d: Data) -> AnimDocument? { try? JSONDecoder().decode(AnimDocument.self, from: d) }

    private func readDocument(_ f: URL) -> (AnimDocument, Bool)? {
        if let d = try? Data(contentsOf: manifest(f)), let doc = Self.decode(d) { return (doc, false) }
        if let d = try? Data(contentsOf: backup(f)), let doc = Self.decode(d) { return (doc, true) }
        return nil
    }

    /// Just the layers and timing, without any artwork.
    func document(_ id: UUID) -> AnimDocument? { readDocument(folder(id))?.0 }

    func load(_ id: UUID, codecTag: UInt8) throws -> Loaded {
        let f = folder(id)
        guard let (read, usedBackup) = readDocument(f) else { throw StoreError.unreadable(f.lastPathComponent) }
        var doc = read
        var tiles: [UUID: TileMap] = [:]
        var lost = 0
        for drawing in doc.drawingIDs {
            let shapes = vector(f, drawing)
            if fm.fileExists(atPath: shapes.path) {
                if let d = try? Data(contentsOf: shapes), let art = try? JSONDecoder().decode(VectorArt.self, from: d) { doc.vectors[drawing] = art } else { lost += 1 }
            }
            let url = cel(f, drawing)
            guard fm.fileExists(atPath: url.path) else { continue } // never drawn on
            if let d = try? Data(contentsOf: url), let t = CelFile.decode(d, codecTag: codecTag) { tiles[drawing] = t } else { lost += 1 }
        }
        return Loaded(document: doc, tiles: tiles, lostDrawings: lost, usedBackup: usedBackup)
    }

    /// Newest first.
    func list() -> [AnimDocument] {
        let items = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return items.filter { $0.pathExtension == "animatrix" }
            .compactMap { readDocument($0)?.0 }
            .sorted { $0.modified > $1.modified }
    }

    func delete(_ id: UUID) throws { try fm.removeItem(at: folder(id)) }

    func rename(_ id: UUID, to name: String) throws {
        guard var (doc, _) = readDocument(folder(id)) else { throw StoreError.unreadable(name) }
        doc.name = name
        try save(doc, changed: [:], codecTag: 0)
    }

    @discardableResult
    func duplicate(_ id: UUID) throws -> AnimDocument {
        guard var (doc, _) = readDocument(folder(id)) else { throw StoreError.unreadable(id.uuidString) }
        doc.id = UUID()
        doc.name += " copy"
        doc.modified = Date()
        try fm.copyItem(at: folder(id), to: folder(doc.id))
        // The copied backup still describes the original, so replace both.
        try? fm.removeItem(at: backup(folder(doc.id)))
        try? fm.removeItem(at: manifest(folder(doc.id)))
        try save(doc, changed: [:], codecTag: 0)
        return doc
    }

    /// Deletes files for drawings and sounds the film no longer uses. Only safe when no undo
    /// history can bring them back, so it runs when a project is opened.
    func removeUnusedDrawings(_ document: AnimDocument) {
        let used = document.drawingIDs
        let heard = document.audioFiles
        for file in (try? fm.contentsOfDirectory(at: audioFolder(folder(document.id)), includingPropertiesForKeys: nil)) ?? [] where !heard.contains(file.lastPathComponent) {
            try? fm.removeItem(at: file)
        }
        let files = (try? fm.contentsOfDirectory(at: cels(folder(document.id)), includingPropertiesForKeys: nil)) ?? []
        for file in files where ["cel", "vector"].contains(file.pathExtension) {
            if let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), !used.contains(id) {
                try? fm.removeItem(at: file)
            }
        }
    }
}
