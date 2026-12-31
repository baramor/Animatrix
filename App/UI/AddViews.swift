import AVFoundation
import SwiftUI

/// How details spread to the other drawings.
struct CarryView: View {
    let model: StudioModel
    @Environment(\.dismiss) private var dismiss
    @State private var way = StudioModel.CarryWay.forward
    @State private var turning = Carry.Turning.automatic
    @State private var degrees = 15.0
    @State private var isLimited = false
    @State private var limit = 4

    var body: some View {
        NavigationStack {
            Form {
                if let problem = model.carryProblem {
                    Section { Label(problem, systemImage: "info.circle") }
                } else {
                    Section {
                        Picker("Direction", selection: $way) { ForEach(StudioModel.CarryWay.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                        Toggle("Only the nearest drawings", isOn: $isLimited)
                        if isLimited { Stepper("\(limit) drawing\(limit == 1 ? "" : "s")", value: $limit, in: 1...100).monospacedDigit() }
                    } footer: {
                        Text("Details stop at the next ones you drew yourself, and turn to meet them.")
                    }
                    Section {
                        Picker("Details", selection: $turning) { ForEach(Carry.Turning.allCases) { Text($0.title).tag($0) } }
                        if turning == .spin {
                            LabeledSlider(title: "Turn each drawing", value: $degrees, range: -90...90) { "\(Int($0.rounded()))°" }
                        }
                    } footer: { Text(about) }
                }
            }
            .navigationTitle("Carry Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Carry") {
                        dismiss()
                        model.carryDetails(way, limit: isLimited ? limit : nil, turning: turning, degrees: degrees)
                    }
                    .disabled(model.carryProblem != nil)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var about: String {
        switch turning {
        case .automatic: return "Moves, stretches and squashes with the drawing below. A plain ball looks the same however it's turned, so to make one roll, choose Roll or Spin."
        case .upright: return "Moves, stretches and squashes with the drawing below, but never turns."
        case .roll: return "Turns as far as a ball would when rolling along the ground."
        case .spin: return "Turns by the same amount on every drawing. Negative numbers turn the other way."
        }
    }
}

/// Which part of a video to draw over.
struct VideoView: View {
    let model: StudioModel
    let video: PickedVideo
    @Environment(\.dismiss) private var dismiss
    @State private var info: VideoFrames.Info?
    @State private var problem: String?
    @State private var start = 0.0
    @State private var length = 5.0
    @State private var step = 1
    @State private var withSound = false
    @State private var preview: UIImage?
    /// Long clips would make the timeline unwieldy.
    private static let longest = 60.0

    private var most: Double { min(Self.longest, max(0.1, (info?.seconds ?? 1) - start)) }

    var body: some View {
        NavigationStack {
            Form {
                if let problem { Section { Label(problem, systemImage: "exclamationmark.triangle") } }
                Section {
                    ZStack {
                        Color.black
                        if let preview { Image(uiImage: preview).resizable().scaledToFit() } else if problem == nil { ProgressView() }
                    }
                    .frame(height: 230)
                    .listRowInsets(EdgeInsets())
                    .accessibilityLabel("Preview of the video")
                }
                if let info {
                    Section {
                        LabeledSlider(title: "Start", value: Binding { start } set: { start = $0; length = min(length, most) }, range: 0...max(0.1, info.seconds - 0.1)) { String(format: "%.1f s", $0) }
                        LabeledSlider(title: "Length", value: Binding { min(length, most) } set: { length = $0 }, range: 0.1...max(0.2, most)) { String(format: "%.1f s", $0) }
                        Picker("New picture every", selection: $step) { ForEach(1...4, id: \.self) { Text($0 == 1 ? "frame" : "\($0) frames").tag($0) } }
                        if info.hasSound { Toggle("Add its sound", isOn: $withSound) }
                    } footer: {
                        Text("Goes under the layer you're on, starting at the playhead. You can hide it, fade it or move it like any layer. It's left out of the finished film.")
                    }
                }
            }
            .navigationTitle("Draw Over Video")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss(); try? FileManager.default.removeItem(at: video.url) } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        dismiss()
                        model.addVideo(video, from: start, seconds: min(length, most), step: step, withSound: withSound)
                    }
                    .disabled(info == nil)
                }
            }
        }
        .interactiveDismissDisabled()
        .task {
            do {
                let i = try await VideoFrames.info(video.url)
                info = i
                length = min(5, i.seconds)
            } catch { problem = error.localizedDescription }
        }
        .task(id: "\(start) \(info != nil)") {
            guard info != nil else { return }
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let image = try? await VideoFrames.maker(video.url, side: 700, exact: false).image(at: CMTime(seconds: start + 0.02, preferredTimescale: 600)).image
            if let image, !Task.isCancelled { preview = UIImage(cgImage: image) }
        }
    }
}

/// The film's named colors.
struct FilmColors: View {
    @Bindable var model: StudioModel
    @State private var isAdding = false
    @State private var renaming: LinkedColor?
    @State private var changing: LinkedColor?
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Film colors").font(.footnote).foregroundStyle(Theme.dim)
                Spacer()
                IconButton(title: "Name this color", symbol: "plus", size: 30) { name = ""; isAdding = true }
            }
            if model.palette.isEmpty {
                Text("Name a color, such as a character's skin, and you can change it later in every drawing at once.")
                    .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(model.palette) { c in
                HStack(spacing: 8) {
                    Button { model.color = c.color } label: {
                        HStack(spacing: 10) {
                            RoundedRectangle(cornerRadius: 7).fill(Color(c.color)).frame(width: 40, height: 30)
                                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(c.color == model.color ? Theme.accent : Theme.line, lineWidth: c.color == model.color ? 2.5 : 1))
                            Text(c.name).font(.subheadline).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Use \(c.name)")
                    Button("Change") { changing = c }.font(.footnote.weight(.medium)).frame(minHeight: 32).accessibilityLabel("Change \(c.name)")
                }
                .contextMenu {
                    Button("Change Everywhere", systemImage: "paintpalette") { changing = c }
                    Button("Rename", systemImage: "pencil") { name = c.name; renaming = c }
                    Button("Remove from List", systemImage: "trash", role: .destructive) { model.removeLinkedColor(c.id) }
                }
            }
        }
        .alert("Name This Color", isPresented: $isAdding) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Add") { model.addLinkedColor(name) }
        }
        .alert("Rename Color", isPresented: Binding { renaming != nil } set: { if !$0 { renaming = nil } }, presenting: renaming) { c in
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { model.renameLinkedColor(c.id, name) }
        }
        .sheet(item: $changing) { ChangeColorView(model: model, entry: $0, color: $0.color) }
    }
}

private struct ChangeColorView: View {
    let model: StudioModel
    let entry: LinkedColor
    @State var color: RGBA
    @State private var hex = ""
    @Environment(\.dismiss) private var dismiss

    private var others: Int { model.otherScenes?.count ?? 0 }
    private var isSame: Bool { color.hex == entry.color.hex }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 0) { Color(entry.color); Color(color) }
                        .frame(height: 90).listRowInsets(EdgeInsets())
                        .accessibilityLabel("Before and after")
                    ColorPicker("New color", selection: Binding { Color(color) } set: { color = RGBA($0); hex = color.hex }, supportsOpacity: false)
                    LabeledContent("Hex") {
                        TextField("Hex", text: $hex).font(.system(.body, design: .monospaced)).multilineTextAlignment(.trailing).textInputAutocapitalization(.characters).autocorrectionDisabled().accessibilityIdentifier("newHex")
                            .onChange(of: hex) { if let c = RGBA(hex: hex) { color = c } }
                    }
                } footer: {
                    Text("Changes this exact color in every drawing, soft edges included. Anything else painted in the same color changes too.")
                }
                Section {
                    Button(others > 0 ? "Change in This Scene" : "Change Everywhere") { go(false) }.disabled(isSame)
                    if others > 0 { Button("Change in the Whole Film") { go(true) }.disabled(isSame) }
                } footer: { if others > 0 { Text("Undo works for this scene. For the whole film, a version is saved first so you can go back.") } }
            }
            .navigationTitle(entry.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .onAppear { hex = color.hex }
    }

    private func go(_ everywhere: Bool) {
        dismiss()
        model.changeLinkedColor(entry.id, to: color, everywhere: everywhere)
    }
}
