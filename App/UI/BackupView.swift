import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let animatrixBackup = UTType(exportedAs: "com.baramor.animatrix.backup", conformingTo: .data)
}

/// Packs films into one file and brings them back.
@MainActor
@Observable
final class BackupModel {
    private(set) var title: String?
    private(set) var progress = 0.0
    /// A finished backup waiting to be put somewhere.
    var ready: URL?
    var message: String?
    /// Goes up when films were added.
    private(set) var added = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    let store: ProjectStore

    init(_ store: ProjectStore) { self.store = store }

    var isBusy: Bool { title != nil }

    private func run<T: Sendable>(_ title: String, _ job: @escaping @Sendable (@escaping (Double) -> Void) throws -> T, then: @escaping (T) -> Void) {
        guard !isBusy else { return }
        self.title = title
        progress = 0
        task = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) {
                var shown = 0.0
                return try job { v in
                    // Once per hundredth is plenty.
                    guard v - shown > 0.01 || v >= 1 else { return }
                    shown = v
                    Task { @MainActor in self?.progress = v }
                }
            }
            do {
                let result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                self?.title = nil
                then(result)
            } catch {
                self?.title = nil
                if !(error is CancellationError) { self?.message = error.localizedDescription }
            }
        }
    }

    func cancel() { task?.cancel() }

    func backUp(_ films: [ProjectStore.FilmInfo], everything: Bool) {
        let store = store, ids = films.map(\.id), library = everything ? StudioModel.library : nil, tips = BrushTips.folder
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        let clean = String((films.first?.name ?? "").unicodeScalars.filter { allowed.contains($0) }.map(Character.init)).trimmingCharacters(in: .whitespaces)
        let day = Date().formatted(.iso8601.year().month().day())
        let name = (everything ? "Animatrix films" : (clean.isEmpty ? "Film" : clean)) + " \(day)"
        run(everything ? "Backing up \(ids.count) film\(ids.count == 1 ? "" : "s")" : "Backing up") { report in
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Backup-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent(name).appendingPathExtension(Backup.fileExtension)
            do { try store.backUp(ids, library: library, tips: tips, to: file, progress: report, isCancelled: { Task.isCancelled }) } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
            return file
        } then: { [weak self] in self?.ready = $0 }
    }

    func restore(_ url: URL) {
        let store = store, library = StudioModel.library, tips = BrushTips.folder
        run("Restoring") { report in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return try store.restore(url, library: library, tips: tips, progress: report, isCancelled: { Task.isCancelled })
        } then: { [weak self] r in
            self?.added += 1
            var parts: [String] = []
            if r.films.count == 1 { parts.append("“\(r.films[0])” is in your gallery.") } else if r.films.count > 1 { parts.append("\(r.films.count) films are in your gallery.") }
            if r.assets > 0 { parts.append("\(r.assets) saved item\(r.assets == 1 ? "" : "s") added to your library.") }
            self?.message = parts.joined(separator: " ")
        }
    }

    /// The file has been moved, or isn't wanted.
    func finished() {
        if let ready { try? FileManager.default.removeItem(at: ready.deletingLastPathComponent()) }
        ready = nil
    }
}

/// Progress, the finished file, and what happened.
struct BackupCover: ViewModifier {
    @Bindable var backup: BackupModel
    func body(content: Content) -> some View {
        content
            .overlay {
                if let title = backup.title {
                    ZStack {
                        Color.black.opacity(0.45).ignoresSafeArea()
                        VStack(spacing: 16) {
                            Text(title).font(.headline)
                            ProgressView(value: backup.progress).frame(width: 220)
                            Button("Cancel") { backup.cancel() }
                        }
                        .padding(26)
                        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 18))
                    }
                    .foregroundStyle(Theme.text).tint(Theme.accent)
                }
            }
            .fileMover(isPresented: Binding { backup.ready != nil } set: { if !$0 { /* cleared when it finishes */ } }, file: backup.ready) { result in
                switch result {
                case .success: backup.message = "Backup saved. Keep it in iCloud Drive or on another device, so it's safe if anything happens to this iPad."
                case .failure(let error): backup.message = "The backup wasn't saved: \(error.localizedDescription)"
                }
                backup.finished()
            } onCancellation: { backup.finished() }
            .alert("Backup", isPresented: Binding { backup.message != nil } set: { if !$0 { backup.message = nil } }) { Button("OK") {} } message: { Text(backup.message ?? "") }
    }
}
