import Foundation

/// Whole films, with their artwork and sound, in one file.
///
/// The file starts with a line of text and then lists every file inside: its path, its size, its
/// contents and a checksum. A last mark says how many there were, so a file cut short is noticed.
enum Backup {
    static let fileExtension = "animatrixbackup"
    private static let magic = Data("ANIMATRIX BACKUP 1\n".utf8)
    private static let piece = 1 << 20

    enum Problem: LocalizedError {
        case notBackup, damaged
        var errorDescription: String? {
            switch self {
            case .notBackup: return "That file isn't an Animatrix backup."
            case .damaged: return "That backup is damaged or incomplete, so nothing was added."
            }
        }
    }

    private static func bytes(_ n: UInt64, _ count: Int) -> Data { Data((0..<count).map { UInt8(n >> (8 * UInt64($0)) & 255) }) }

    /// Adler-32, which is quick and catches damage.
    private struct Sum {
        private var a: UInt32 = 1, b: UInt32 = 0
        mutating func add(_ d: Data) {
            d.withUnsafeBytes { p in
                var i = 0
                while i < p.count {
                    let end = min(i + 5552, p.count)
                    while i < end { a &+= UInt32(p[i]); b &+= a; i += 1 }
                    a %= 65521; b %= 65521
                }
            }
        }
        var value: UInt64 { UInt64(b) << 16 | UInt64(a) }
    }

    /// Packs folders, each under a name of its own.
    static func write(_ folders: [(name: String, url: URL)], to file: URL, progress: (Double) -> Void = { _ in }, isCancelled: () -> Bool = { false }) throws {
        let fm = FileManager.default
        var list: [(path: String, url: URL, size: UInt64)] = []
        for f in folders {
            let paths = (try? fm.subpathsOfDirectory(atPath: f.url.path)) ?? []
            for p in paths.sorted() {
                let u = f.url.appendingPathComponent(p)
                let info = try fm.attributesOfItem(atPath: u.path)
                guard info[.type] as? FileAttributeType == .typeRegular else { continue }
                list.append((f.name + "/" + p, u, (info[.size] as? NSNumber)?.uint64Value ?? 0))
            }
        }
        fm.createFile(atPath: file.path, contents: nil)
        let out = try FileHandle(forWritingTo: file)
        defer { try? out.close() }
        try out.write(contentsOf: magic)
        let total = max(1, list.reduce(0) { $0 + $1.size })
        var done: UInt64 = 0
        for item in list {
            let name = Data(item.path.utf8)
            try out.write(contentsOf: Data([1]) + bytes(UInt64(name.count), 4) + name + bytes(item.size, 8))
            let input = try FileHandle(forReadingFrom: item.url)
            defer { try? input.close() }
            var sum = Sum(), left = item.size
            while left > 0 {
                if isCancelled() { throw CancellationError() }
                guard let d = try input.read(upToCount: Int(min(left, UInt64(piece)))), !d.isEmpty else { throw Problem.damaged }
                try out.write(contentsOf: d)
                sum.add(d)
                left -= UInt64(d.count)
                done += UInt64(d.count)
                progress(Double(done) / Double(total))
            }
            try out.write(contentsOf: bytes(sum.value, 4))
        }
        try out.write(contentsOf: Data([0]) + bytes(UInt64(list.count), 4))
    }

    /// Unpacks into an empty folder.
    static func read(_ file: URL, into folder: URL, progress: (Double) -> Void = { _ in }, isCancelled: () -> Bool = { false }) throws {
        let fm = FileManager.default
        guard let input = try? FileHandle(forReadingFrom: file) else { throw Problem.notBackup }
        defer { try? input.close() }
        let total = max(1, ((try? fm.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.uint64Value ?? 1)
        func take(_ n: Int) throws -> Data {
            guard n > 0 else { return Data() }
            var d = Data()
            while d.count < n { guard let more = try input.read(upToCount: n - d.count), !more.isEmpty else { throw Problem.damaged }; d.append(more) }
            return d
        }
        func number(_ n: Int) throws -> UInt64 { try take(n).enumerated().reduce(0) { $0 | UInt64($1.element) << (8 * UInt64($1.offset)) } }
        guard let head = try? take(magic.count), head == magic else { throw Problem.notBackup }
        var count: UInt64 = 0, read: UInt64 = 0
        while true {
            let mark = try take(1)[0]
            if mark == 0 {
                guard try number(4) == count else { throw Problem.damaged }
                return
            }
            guard mark == 1 else { throw Problem.damaged }
            let length = try number(4)
            guard length > 0, length < 4096, let path = String(data: try take(Int(length)), encoding: .utf8) else { throw Problem.damaged }
            // Nothing may be written outside the folder.
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }), !path.contains("\0"), !path.contains("\\") else { throw Problem.damaged }
            let size = try number(8)
            guard size <= total else { throw Problem.damaged }
            let to = folder.appendingPathComponent(path)
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard fm.createFile(atPath: to.path, contents: nil) else { throw Problem.damaged }
            let out = try FileHandle(forWritingTo: to)
            defer { try? out.close() }
            var sum = Sum(), left = size
            while left > 0 {
                if isCancelled() { throw CancellationError() }
                let d = try take(Int(min(left, UInt64(piece))))
                try out.write(contentsOf: d)
                sum.add(d)
                left -= UInt64(d.count)
                read += UInt64(d.count)
                progress(min(1, Double(read) / Double(total)))
            }
            guard try number(4) == sum.value else { throw Problem.damaged }
            count += 1
        }
    }
}

extension ProjectStore {
    struct Restored: Equatable { var films: [String] = []; var assets = 0 }

    func backUp(_ films: [UUID], library: ProjectStore? = nil, tips: URL? = nil, to file: URL, progress: (Double) -> Void = { _ in }, isCancelled: () -> Bool = { false }) throws {
        var folders = films.map { (name: "films/" + folder($0).lastPathComponent, url: folder($0)) }
        if let library { folders.append(("library", library.root)) }
        if let tips { folders.append(("tips", tips)) }
        try Backup.write(folders, to: file, progress: progress, isCancelled: isCancelled)
    }

    /// Adds everything in a backup. Nothing already here is replaced: a film that exists is added again beside it.
    func restore(_ file: URL, library: ProjectStore? = nil, tips: URL? = nil, progress: (Double) -> Void = { _ in }, isCancelled: () -> Bool = { false }) throws -> Restored {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        // On the same disk as the films, so moving them in is instant.
        let staging = root.appendingPathComponent("Restoring-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        try Backup.read(file, into: staging, progress: progress, isCancelled: isCancelled)
        var out = Restored()
        let inside = ProjectStore(root: staging.appendingPathComponent("films", isDirectory: true))
        // Every film has to open before any is added.
        let films = inside.films()
        for f in films { _ = try inside.loadFilm(f.id) }
        for f in films {
            var id = f.id, name = f.name
            if fm.fileExists(atPath: folder(id).path) {
                id = try inside.duplicateFilm(f.id)
                name = f.name + " (from backup)"
                try inside.renameFilm(id, to: name)
            }
            try fm.moveItem(at: inside.folder(id), to: folder(id))
            out.films.append(name)
        }
        if let library {
            let saved = ProjectStore(root: staging.appendingPathComponent("library", isDirectory: true))
            try fm.createDirectory(at: library.root, withIntermediateDirectories: true)
            for a in saved.list() where !fm.fileExists(atPath: library.folder(a.id).path) {
                try fm.moveItem(at: saved.folder(a.id), to: library.folder(a.id))
                out.assets += 1
            }
        }
        if let tips {
            let from = staging.appendingPathComponent("tips", isDirectory: true)
            try fm.createDirectory(at: tips, withIntermediateDirectories: true)
            for t in (try? fm.contentsOfDirectory(at: from, includingPropertiesForKeys: nil)) ?? [] {
                let to = tips.appendingPathComponent(t.lastPathComponent)
                if !fm.fileExists(atPath: to.path) { try fm.moveItem(at: t, to: to) }
            }
        }
        if out.films.isEmpty && out.assets == 0 { throw Backup.Problem.notBackup }
        return out
    }
}
