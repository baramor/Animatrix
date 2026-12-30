import SwiftUI

struct FilmSettingsView: View {
    let model: StudioModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name)
                Picker("Frame rate", selection: Binding { model.document.fps } set: { v in
                    model.stop()
                    model.edit("Frame Rate") { $0.fps = v }
                }) { ForEach(AnimDocument.frameRates, id: \.self) { Text("\($0) fps").tag($0) } }
                Section {
                    Toggle("Transparent background", isOn: Binding { model.document.transparentBackground } set: { v in model.edit("Background") { $0.transparentBackground = v } })
                    ColorPicker("Background color", selection: Binding { Color(model.document.background) } set: { c in model.editLive { $0.background = RGBA(c) } }, supportsOpacity: false)
                        .disabled(model.document.transparentBackground)
                }
                if model.hasSound {
                    Toggle("Film lasts as long as its sound", isOn: Binding { model.document.ignoresAudioLength != true } set: { v in model.edit("Film Length") { $0.ignoresAudioLength = v ? nil : true } })
                }
                LabeledContent("Canvas", value: "\(model.document.width) × \(model.document.height) px")
                LabeledContent("Length", value: String(format: "%d frames, %.1f seconds", model.document.frameCount, Double(model.document.frameCount) / Double(model.document.fps)))
            }
            .navigationTitle("Film Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onAppear { name = model.document.name }
        .onDisappear {
            model.endLiveEdit("Background Color")
            let n = name.trimmingCharacters(in: .whitespaces)
            if !n.isEmpty, n != model.document.name { model.edit("Rename Film") { $0.name = n } }
        }
    }
}

struct ExportView: View {
    let model: StudioModel
    @Environment(\.dismiss) private var dismiss
    @State private var options = ExportOptions()
    @State private var progress: Double?
    @State private var task: Task<Void, Never>?
    @State private var result: URL?
    @State private var problem: String?

    private var exporter: Exporter { Exporter(renderer: model.renderer, document: model.document, currentFrame: model.currentFrame, options: options, sounds: model.sounds) }

    /// Keeps the long side within 4K.
    private var scales: [Double] {
        [0.25, 0.5, 1, 2].filter { Double(max(model.document.outputWidth, model.document.outputHeight)) * $0 <= 4096 }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Format", selection: $options.format) { ForEach(ExportOptions.Format.allCases) { Text($0.title).tag($0) } }
                    if options.format != .svg { Picker("Size", selection: $options.scale) {
                        ForEach(scales, id: \.self) { s in
                            Text(verbatim: "\(Int(Double(model.document.outputWidth) * s)) × \(Int(Double(model.document.outputHeight) * s))").tag(s)
                        }
                    }
                    }
                    if options.format.hasSound && model.hasSound { Toggle("Include sound", isOn: $options.includesSound) }
                    if options.format.allowsTransparency { Toggle("Transparent background", isOn: $options.transparent) }
                    if !options.format.isOneFrame && options.format != .sequence {
                        Stepper("Play through \(options.repeats)×", value: $options.repeats, in: 1...20)
                    }
                } footer: {
                    if !options.format.isOneFrame {
                        let r = model.document.activeRange
                        Text("Frames \(r.first + 1) to \(r.last + 1) at \(model.document.fps) fps.")
                    }
                }
                Section {
                    if let progress {
                        ProgressView(value: progress) { Text("Rendering \(Int(progress * 100))%").monospacedDigit() }
                        Button("Cancel", role: .cancel) { task?.cancel() }
                    } else if let result {
                        ShareLink(item: result) { Label("Share or Save \(result.lastPathComponent)", systemImage: "square.and.arrow.up") }
                        Button("Export Again") { start() }
                    } else {
                        Button("Export") { start() }.fontWeight(.semibold)
                    }
                    if let problem { Text(problem).foregroundStyle(Theme.playhead) }
                }
            }
            .navigationTitle("Export")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .interactiveDismissDisabled(progress != nil)
        .onChange(of: options.format) { result = nil }
        .onChange(of: options.scale) { result = nil }
        .onChange(of: options.transparent) { result = nil }
        .onChange(of: options.repeats) { result = nil }
        .onChange(of: options.includesSound) { result = nil }
        .onAppear { options.transparent = model.document.transparentBackground }
        .onDisappear {
            task?.cancel()
            model.canvasChanged()
        }
    }

    private func start() {
        problem = nil
        result = nil
        progress = 0
        let job = exporter
        task = Task {
            do { result = try await job.run { progress = $0 } } catch is CancellationError {} catch { problem = error.localizedDescription }
            progress = nil
            model.canvasChanged()
        }
    }
}
