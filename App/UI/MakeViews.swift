import PhotosUI
import SwiftUI

/// Tracing settings with a live preview.
struct TraceView: View {
    let model: StudioModel
    @Environment(\.dismiss) private var dismiss
    @State private var options = Tracer.Options()
    @State private var wholeLayer = true
    @State private var preview: UIImage?
    @State private var shapes = 0
    @State private var isTracing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ZStack {
                        Color.white
                        if let preview { Image(uiImage: preview).resizable().scaledToFit() }
                        if isTracing { ProgressView().tint(.gray) }
                        if !isTracing && preview == nil { Text("Move the playhead to a painted drawing to see a preview.").font(.footnote).foregroundStyle(.gray).padding() }
                    }
                    .aspectRatio(CGFloat(model.document.width) / CGFloat(model.document.height), contentMode: .fit)
                    .listRowInsets(EdgeInsets())
                    .accessibilityLabel("Preview of the traced drawing")
                } footer: { if preview != nil { Text("\(shapes) shape\(shapes == 1 ? "" : "s")").monospacedDigit() } }
                Section {
                    LabeledSlider(title: "Colors, up to", value: Binding { Double(options.colors) } set: { options.colors = Int($0.rounded()) }, range: 2...24, format: { "\(Int($0.rounded()))" })
                    LabeledSlider(title: "Detail", value: $options.detail)
                    if (model.activeLayer?.exposures.count ?? 0) > 1 {
                        Picker("Trace", selection: $wholeLayer) { Text("Every Drawing").tag(true); Text("This Drawing").tag(false) }.pickerStyle(.segmented)
                    }
                } footer: { Text("Makes a new vector layer you can recolor, reshape and enlarge. Flat colors and clean lines trace best. Your painted layer isn't changed.") }
            }
            .navigationTitle("Trace to Shapes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Trace") {
                        dismiss()
                        model.trace(options, wholeLayer: wholeLayer)
                    }
                }
            }
        }
        .task(id: options) { await refresh() }
    }

    private func refresh() async {
        guard let source = model.tracingSource() else { return }
        // Wait for the slider to rest.
        try? await Task.sleep(for: .milliseconds(preview == nil ? 1 : 250))
        guard !Task.isCancelled else { return }
        isTracing = true
        let options = options
        let made = await Task.detached(priority: .userInitiated) { () -> (CGImage?, Int) in
            let art = Tracer.trace(Bitmap(source.tiles, width: source.width, height: source.height, codec: source.codec), options)
            return (VectorRaster.thumbnail(art, width: source.width, height: source.height, maxSide: 900), art.shapes.count)
        }.value
        guard !Task.isCancelled else { return }
        preview = made.0.map { UIImage(cgImage: $0) }
        shapes = made.1
        isTracing = false
    }
}

/// Artwork saved for reuse.
struct LibraryView: View {
    let model: StudioModel
    @Environment(\.dismiss) private var dismiss
    @State private var assets: [AnimDocument] = []
    @State private var search = ""
    @State private var saving: AnimDocument.AssetPart?
    @State private var renaming: AnimDocument?
    @State private var name = ""

    private var found: [AnimDocument] { search.isEmpty ? assets : assets.filter { $0.name.localizedCaseInsensitiveContains(search) } }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 200), spacing: 14)], spacing: 16) { ForEach(found) { tile($0) } }.padding(18)
                if assets.isEmpty {
                    ContentUnavailableView("Nothing Saved Yet", systemImage: "books.vertical", description: Text("Save a drawing, a layer or a rigged character here, then use it in any film."))
                        .padding(.top, 60)
                }
            }
            .background(Theme.backdrop)
            .navigationTitle("Library")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "Search your library")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Menu("Save") {
                        Button("This Drawing", systemImage: "photo") { ask(.drawing) }.disabled(model.activeExposure == nil)
                        Button("Whole Layer", systemImage: "square.stack") { ask(.layer) }
                        if model.document.hasCharacter(model.activeLayerID) { Button("Rigged Character", systemImage: "figure.walk") { ask(.character) } }
                        if let g = model.document.group(model.activeGroupID ?? model.activeLayer?.group) { Button("Group “\(g.name)”", systemImage: "folder") { ask(.group) } }
                    }
                }
            }
        }
        .onAppear(perform: reload)
        .alert("Save to Library", isPresented: Binding { saving != nil } set: { if !$0 { saving = nil } }, presenting: saving) { part in
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") { model.saveAsset(part, name: clean("Untitled")); reload() }
        }
        .alert("Rename", isPresented: Binding { renaming != nil } set: { if !$0 { renaming = nil } }, presenting: renaming) { a in
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { attempt { try StudioModel.library.rename(a.id, to: clean(a.name)) } }
        }
    }

    private func clean(_ other: String) -> String {
        let n = name.trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? other : n
    }
    private func ask(_ part: AnimDocument.AssetPart) {
        name = (part == .group ? model.document.group(model.activeLayer?.group)?.name : model.activeLayer?.name) ?? ""
        saving = part
    }
    private func reload() { assets = StudioModel.library.list() }
    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { model.show(error.localizedDescription) }
        reload()
    }

    private func tile(_ a: AnimDocument) -> some View {
        Button {
            dismiss()
            model.insertAsset(a.id)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    // Mid gray shows both dark and light artwork.
                    Color(white: 0.78)
                    if let i = UIImage(contentsOfFile: StudioModel.library.thumbnailURL(a.id).path) { Image(uiImage: i).resizable().scaledToFit().padding(8) }
                }
                .frame(height: 110).clipShape(RoundedRectangle(cornerRadius: 10))
                Text(a.name).font(.subheadline.weight(.medium)).lineLimit(1)
                Text((a.rigs == nil ? "" : "Rigged, ") + (a.frameCount == 1 ? "1 drawing" : String(format: "%.1f s", Double(a.frameCount) / Double(a.fps)))).font(.caption).foregroundStyle(Theme.dim)
            }
            .foregroundStyle(Theme.text)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Add \(a.name)")
        .contextMenu {
            Button("Rename", systemImage: "pencil") { name = a.name; renaming = a }
            Button("Delete", systemImage: "trash", role: .destructive) { attempt { try StudioModel.library.delete(a.id) } }
        }
    }
}

/// Covers the studio while artwork is being made.
struct BusyCover: View {
    let model: StudioModel
    var body: some View {
        if let busy = model.busy {
            ZStack {
                Color.black.opacity(0.45).ignoresSafeArea()
                VStack(spacing: 16) {
                    Text(busy.title).font(.headline)
                    ProgressView(value: busy.progress).frame(width: 220)
                    Button("Cancel") { model.cancelWork() }.keyboardShortcut(.escape, modifiers: [])
                }
                .padding(26)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 18))
            }
            .transition(.opacity)
        }
    }
}
