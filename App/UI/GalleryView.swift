import SwiftUI

struct GalleryView: View {
    let store: ProjectStore
    let backup: BackupModel
    let open: (UUID) -> Void
    @State private var films: [ProjectStore.FilmInfo] = []
    @State private var isCreating = false
    @State private var isRestoring = false
    @State private var renaming: ProjectStore.FilmInfo?
    @State private var deleting: ProjectStore.FilmInfo?
    @State private var name = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Animatrix").font(.system(size: 32, weight: .bold)).kerning(-0.6)
                Spacer()
                Menu {
                    Button("Back Up All Films", systemImage: "externaldrive.badge.plus") { backup.backUp(films, everything: true) }.disabled(films.isEmpty)
                    Button("Restore from Backup", systemImage: "arrow.counterclockwise") { isRestoring = true }
                } label: {
                    Label("Backup", systemImage: "externaldrive").fontWeight(.medium)
                        .padding(.horizontal, 16).frame(height: 44)
                        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 11))
                }
                .padding(.trailing, 8)
                Button { isCreating = true } label: {
                    Label("New Film", systemImage: "plus").fontWeight(.semibold)
                        .padding(.horizontal, 18).frame(height: 44)
                        .foregroundStyle(Theme.onAccent)
                        .background(Theme.accent, in: RoundedRectangle(cornerRadius: 11))
                }
                .buttonStyle(PressStyle())
                .keyboardShortcut("n")
            }
            .padding(.horizontal, 32).padding(.vertical, 24)

            if films.isEmpty {
                ContentUnavailableView("No films yet", systemImage: "film.stack", description: Text("Tap New Film to set a canvas size and start drawing."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 230, maximum: 340), spacing: 24)], spacing: 28) {
                        ForEach(films) { card($0) }
                    }
                    .padding(.horizontal, 32).padding(.bottom, 32)
                }
            }
        }
        .background(Theme.backdrop)
        .foregroundStyle(Theme.text)
        .tint(Theme.accent)
        .onAppear(perform: reload)
        .onChange(of: backup.added) { reload() }
        .fileImporter(isPresented: $isRestoring, allowedContentTypes: [.animatrixBackup, .data]) { result in
            switch result {
            case .success(let url): backup.restore(url)
            case .failure(let error): problem = error.localizedDescription
            }
        }
        .sheet(isPresented: $isCreating) {
            NewFilmView { doc in attempt { try store.save(doc, changed: [:], codecTag: 1); open(doc.id) } }
        }
        .alert("Rename Film", isPresented: Binding { renaming != nil } set: { if !$0 { renaming = nil } }, presenting: renaming) { film in
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                let n = name.trimmingCharacters(in: .whitespaces)
                if !n.isEmpty { attempt { try store.renameFilm(film.id, to: n) } }
            }
        }
        .alert("Delete Film?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } }, presenting: deleting) { film in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { attempt { try store.deleteFilm(film.id) } }
        } message: { Text("“\($0.name)” and all its drawings will be deleted. This can't be undone.") }
        .alert("Something Went Wrong", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {
            Button("OK") {}
        } message: { Text(problem ?? "") }
    }

    private func reload() { films = store.films() }
    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { problem = error.localizedDescription }
        reload()
    }

    private func card(_ film: ProjectStore.FilmInfo) -> some View {
        Button { open(film.id) } label: {
            VStack(alignment: .leading, spacing: 10) {
                ZStack {
                    Color(film.background)
                    if let image = UIImage(contentsOfFile: film.thumbnail.path) { Image(uiImage: image).resizable().scaledToFit() }
                }
                .aspectRatio(16 / 10, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 2) {
                    Text(film.name).font(.headline).lineLimit(1)
                    Text("\(film.scenes > 1 ? "\(film.scenes) scenes, " : "")\(String(format: "%.1f", film.seconds)) s at \(film.fps) fps, edited \(film.modified.formatted(.relative(presentation: .named)))")
                        .font(.footnote).foregroundStyle(Theme.dim).lineLimit(1)
                }
            }
        }
        .buttonStyle(PressStyle())
        .contextMenu {
            Button("Rename", systemImage: "pencil") { name = film.name; renaming = film }
            Button("Duplicate", systemImage: "plus.square.on.square") { attempt { try store.duplicateFilm(film.id) } }
            Button("Back Up", systemImage: "externaldrive.badge.plus") { backup.backUp([film], everything: false) }
            Button("Delete", systemImage: "trash", role: .destructive) { deleting = film }
        }
    }
}

struct NewFilmView: View {
    let create: (AnimDocument) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = "Untitled"
    @State private var size = 1
    @State private var width = 1920
    @State private var height = 1080
    @State private var fps = 24

    private static let sizes = [("HD 720p", 1280, 720), ("Full HD 1080p", 1920, 1080), ("4K UHD", 3840, 2160), ("Square", 2048, 2048), ("Vertical video", 1080, 1920), ("Pixel art", 256, 192)]
    private var isValid: Bool { (16...4096).contains(width) && (16...4096).contains(height) }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name)
                Section {
                    Picker("Canvas", selection: $size) {
                        ForEach(Self.sizes.indices, id: \.self) { Text(Self.sizes[$0].0).tag($0) }
                        Text("Custom").tag(-1)
                    }
                    if size < 0 {
                        LabeledContent("Width") { TextField("Width", value: $width, format: .number.grouping(.never)).keyboardType(.numberPad).multilineTextAlignment(.trailing) }
                        LabeledContent("Height") { TextField("Height", value: $height, format: .number.grouping(.never)).keyboardType(.numberPad).multilineTextAlignment(.trailing) }
                    }
                } footer: {
                    Text(verbatim: isValid ? "\(width) × \(height) pixels" : "Width and height must be between 16 and 4096.").monospacedDigit()
                }
                Picker("Frame rate", selection: $fps) { ForEach(AnimDocument.frameRates, id: \.self) { Text("\($0) fps").tag($0) } }
            }
            .navigationTitle("New Film")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        let n = name.trimmingCharacters(in: .whitespaces)
                        dismiss()
                        create(.new(name: n.isEmpty ? "Untitled" : n, width: width, height: height, fps: fps))
                    }
                    .disabled(!isValid)
                }
            }
        }
        .onChange(of: size) { if size >= 0 { (width, height) = (Self.sizes[size].1, Self.sizes[size].2) } }
    }
}
