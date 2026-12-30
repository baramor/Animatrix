import SwiftUI

/// Earlier states of the film, kept automatically and by hand.
struct VersionsView: View {
    let film: FilmModel
    /// Closes the sheet this is shown in.
    let close: () -> Void
    @State private var versions: [FilmVersion] = []
    @State private var isNaming = false
    @State private var name = ""
    @State private var restoring: FilmVersion?

    var body: some View {
        List {
            Section {
                Button("Save a Version Now", systemImage: "bookmark") { name = ""; isNaming = true }
            } footer: { Text("Animatrix also keeps a version every so often while you work, and holds on to the last \(ProjectStore.automaticVersions). Versions cover the whole film.") }
            Section {
                ForEach(versions) { v in
                    HStack(spacing: 12) {
                        ZStack {
                            Color.white
                            if let i = picture(v) { Image(uiImage: i).resizable().scaledToFit() }
                        }
                        .frame(width: 96, height: 54).clipShape(RoundedRectangle(cornerRadius: 6))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(v.name ?? "Saved automatically").fontWeight(v.name == nil ? .regular : .semibold)
                            Text("\(v.date.formatted(date: .abbreviated, time: .shortened)), \(v.scenes) scene\(v.scenes == 1 ? "" : "s"), \(String(format: "%.1f", v.seconds)) s").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Menu {
                            Button("Go Back to This", systemImage: "clock.arrow.circlepath") { restoring = v }
                            Button("Open as a New Film", systemImage: "plus.square.on.square") { film.copyVersion(v) }
                            Button("Delete", systemImage: "trash", role: .destructive) { film.store.deleteVersion(v.id, of: film.film.id); reload() }
                        } label: { Image(systemName: "ellipsis.circle").font(.title3).frame(width: 40, height: 40) }
                        .accessibilityLabel("Version options")
                    }
                }
                if versions.isEmpty { Text("No versions yet.").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Version History")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: reload)
        .alert("Save a Version", isPresented: $isNaming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let n = name.trimmingCharacters(in: .whitespaces)
                film.saveVersion(n.isEmpty ? "Version \(versions.count + 1)" : n)
                reload()
            }
        }
        .alert("Go Back to This Version?", isPresented: Binding { restoring != nil } set: { if !$0 { restoring = nil } }, presenting: restoring) { v in
            Button("Cancel", role: .cancel) {}
            Button("Go Back") { close(); film.restore(v) }
        } message: { _ in Text("The film as it is now is kept as a version too, so you can return to it.") }
        .alert("Something Went Wrong", isPresented: Binding { film.problem != nil } set: { if !$0 { film.problem = nil } }) {
            Button("OK") {}
        } message: { Text(film.problem ?? "") }
    }

    private func reload() { versions = film.store.versions(of: film.film.id) }

    private func picture(_ v: FilmVersion) -> UIImage? {
        film.store.versionStore(v.id, of: film.film.id).films().first.flatMap { UIImage(contentsOfFile: $0.thumbnail.path) }
    }
}
