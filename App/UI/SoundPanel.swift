import SwiftUI
import UniformTypeIdentifiers

struct SoundPanel: View {
    @Bindable var model: StudioModel
    @State private var isImporting = false
    @State private var words = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            palette
            HStack(spacing: 8) {
                big("Import", "square.and.arrow.down", isOn: false) { isImporting = true }
                    .disabled(model.isLoadingSound || model.isRecording)
                big(model.isRecording ? "Stop" : "Record", model.isRecording ? "stop.fill" : "mic", isOn: model.isRecording) { model.toggleRecording() }
                    .disabled(model.isLoadingSound)
            }
            if model.isRecording { RecordingMeter(model: model) }
            if model.isLoadingSound { ProgressView("Reading sound…").font(.footnote) }
            if let clip = model.selectedClip { controls(clip) } else {
                Text(model.hasSound ? "Tap a sound in the timeline to change it." : "Sound starts at the playhead. Import music, effects or dialogue, or record your own voice.")
                    .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
            if model.hasSound { Toggle("Hear sound while scrubbing", isOn: $model.scrubsSound) }
            Theme.line.frame(height: 1)
            lipSync
        }
        .font(.subheadline)
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.audio]) { result in
            switch result {
            case .success(let url): Task { await model.importSound(url) }
            case .failure(let error): model.show(error.localizedDescription)
            }
        }
    }

    private func big(_ title: String, _ symbol: String, isOn: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 40)
                .foregroundStyle(isOn ? .white : Theme.text)
                .background(isOn ? Theme.playhead : Theme.raised, in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(PressStyle())
    }

    @ViewBuilder private func controls(_ clip: AudioClip) -> some View {
        Theme.line.frame(height: 1)
        HStack {
            Text(clip.name).fontWeight(.semibold).lineLimit(1)
            Spacer()
            Text(String(format: "%.1f s", clip.duration)).foregroundStyle(Theme.dim).monospacedDigit()
        }
        slider("Volume", clip.volume, 0...1.5, clip.id, { "\(Int(($0 * 100).rounded()))%" }) { $0.volume = $1 }
        slider("Fade in", clip.fadeIn, 0...min(5, clip.duration), clip.id, { String(format: "%.1f s", $0) }) { $0.fadeIn = $1 }
        slider("Fade out", clip.fadeOut, 0...min(5, clip.duration), clip.id, { String(format: "%.1f s", $0) }) { $0.fadeOut = $1 }
        HStack {
            Button("Split at Playhead") { model.splitClip() }
            Spacer()
            Button("Delete Sound", role: .destructive) { model.deleteClip(clip.id) }
        }
        .font(.footnote.weight(.medium))
    }

    private func slider(_ title: String, _ value: Double, _ range: ClosedRange<Double>, _ id: UUID, _ format: @escaping (Double) -> String, _ set: @escaping (inout AudioClip, Double) -> Void) -> some View {
        LabeledSlider(title: title, value: Binding { value } set: { v in model.editClip(id, title, live: true) { set(&$0, v) } }, range: range, format: format,
                      onEnd: { model.endLiveEdit(title) })
    }

    @ViewBuilder private var palette: some View {
        if let layer = model.activeLayer, layer.mouths != nil {
            let now = model.activeExposure.flatMap { layer.mouth(of: $0) }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                ForEach(Mouth.allCases) { m in
                    Button { model.setMouth(m) } label: {
                        VStack(spacing: 2) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 5).fill(Color(white: 0.9))
                                MouthPicture(model: model, drawing: layer.mouths?[m.rawValue])
                            }
                            .frame(height: 34)
                            Text(m.title).font(.caption2).lineLimit(1).foregroundStyle(now == m ? Theme.onAccent : Theme.text)
                        }
                        .padding(4)
                        .background(now == m ? Theme.accent : Theme.raised, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(PressStyle())
                    .contextMenu { Button("Use Current Drawing as \(m.title)") { model.useCurrentDrawing(as: m) } }
                    .accessibilityLabel("\(m.title) mouth")
                }
            }
            Text("Tap to change the mouth at the playhead. Redraw a shape once and it changes everywhere. Touch and hold to use your own drawing for a shape.")
                .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            Theme.line.frame(height: 1)
        }
    }

    @ViewBuilder private var lipSync: some View {
        Text("Lip-Sync").fontWeight(.semibold)
        if let clip = model.selectedClip {
            TextField("What is said (optional)", text: $words, axis: .vertical)
                .lineLimit(1...4)
                .padding(10).background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
            Button { Task { await model.suggestMouths(for: clip, words: words) } } label: {
                Text(model.isListening ? "Listening…" : "Suggest Mouth Shapes").fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 40)
                    .foregroundStyle(Theme.onAccent).background(Theme.accent, in: RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(PressStyle())
            .disabled(model.isListening)
            Text("Typing the words gives better shapes. Without them, shapes are guessed from the sound.")
                .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
        }
        if model.activeLayer?.mouths == nil {
            Button("Add Mouth Layer") { model.addMouthLayer() }
            if model.activeExposure != nil {
                Menu("Use This Layer's Drawings as Mouths") {
                    ForEach(Mouth.allCases) { m in Button("This Drawing Is \(m.title)") { model.useCurrentDrawing(as: m) } }
                }
            }
        }
    }
}

/// A mouth drawing cropped to its artwork.
private struct MouthPicture: View {
    let model: StudioModel
    let drawing: UUID?
    var body: some View {
        if let drawing, let art = model.document.vectors[drawing], let box = art.bounds, box.width > 0, box.height > 0 {
            Canvas { context, size in
                let s = min((size.width - 6) / box.width, (size.height - 6) / box.height, size.width / CGFloat(max(model.document.width, 1)) * 4)
                let m = CGAffineTransform(translationX: -box.midX, y: -box.midY).concatenating(CGAffineTransform(scaleX: s, y: s))
                    .concatenating(CGAffineTransform(translationX: size.width / 2, y: size.height / 2))
                context.withCGContext { VectorRaster.draw(art, in: $0, matrix: m) }
            }
        } else if let drawing, let image = model.thumbnails[drawing] {
            Image(uiImage: image).resizable().scaledToFit()
        } else {
            Image(systemName: "plus").font(.caption).foregroundStyle(.gray)
        }
    }
}

private struct RecordingMeter: View {
    let model: StudioModel
    var body: some View {
        GeometryReader { g in
            Capsule().fill(Theme.raised)
                .overlay(alignment: .leading) { Capsule().fill(Theme.playhead).frame(width: max(8, g.size.width * model.recordingLevel)) }
        }
        .frame(height: 8)
        .accessibilityLabel("Microphone level")
    }
}

/// One sound track on the timeline.
struct SoundRow: View {
    let model: StudioModel
    let track: AudioTrack
    let cell: Double
    let visible: ClosedRange<Int>
    let width: CGFloat

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.white.opacity(0.01)
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { tap in
                    model.stop()
                    model.selectedClipID = nil
                    model.go(to: Int(tap.location.x / cell))
                })
            ForEach(track.clips) { clip in SoundClipView(model: model, clip: clip, cell: cell, visible: visible) }
        }
        .frame(width: width, height: TimelineTracks.row, alignment: .topLeading)
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
        .opacity(track.isMuted ? 0.4 : 1)
    }
}

/// Tap to pick, press and drag to move, drag the ends to trim.
private struct SoundClipView: View {
    let model: StudioModel
    let clip: AudioClip
    let cell: Double
    let visible: ClosedRange<Int>
    @State private var shift = 0.0
    @State private var isLifted = false
    @State private var showsMenu = false
    /// The clip as it will be once an end stops being dragged.
    @State private var trimmed: AudioClip?

    var body: some View {
        let c = trimmed ?? clip, fps = model.document.fps
        let isPicked = model.selectedClipID == clip.id
        let points = cell * Double(fps) // per second
        let w = max(4, c.duration * points)
        let shape = RoundedRectangle(cornerRadius: 6)
        ZStack(alignment: .leading) {
            shape.fill(Theme.accent.opacity(isPicked ? 0.32 : 0.18))
            if let sound = model.sounds[clip.file] {
                // Only the part on screen is drawn, so long music stays quick.
                let from = max(0, Double(visible.lowerBound - c.start) * cell), to = min(w, Double(visible.upperBound - c.start) * cell)
                if to > from {
                    Canvas { context, size in
                        var path = Path()
                        for x in stride(from: 0.0, to: Double(size.width), by: 2) {
                            let t = c.offset + (from + x) / points
                            let a = Int(t * Double(Sound.peaksPerSecond)), b = max(a + 1, Int((t + 2 / points) * Double(Sound.peaksPerSecond)))
                            guard a < sound.peaks.count else { break }
                            let peak = sound.peaks[a..<min(b, sound.peaks.count)].max() ?? 0
                            let h = max(1, Double(size.height) * pow(Double(peak), 0.7) * min(1, c.gain(t - c.offset)))
                            path.addRect(CGRect(x: x, y: (Double(size.height) - h) / 2, width: 1.4, height: h))
                        }
                        context.fill(path, with: .color(Theme.accent))
                    }
                    .frame(width: to - from)
                    .offset(x: from)
                    .allowsHitTesting(false)
                }
            }
            Text(clip.name).font(.system(size: 10, weight: .semibold)).lineLimit(1).padding(.horizontal, 7).frame(maxHeight: .infinity, alignment: .top).padding(.top, 3).allowsHitTesting(false)
        }
        .frame(width: w, height: TimelineTracks.row - 8)
        .clipShape(shape)
        .overlay(shape.strokeBorder(isPicked ? Theme.accent : Theme.accent.opacity(0.4), lineWidth: isPicked ? 2 : 1))
        .overlay(alignment: .leading) { if isPicked { grip(start: true) } }
        .overlay(alignment: .trailing) { if isPicked { grip(start: false) } }
        .contentShape(Rectangle())
        .shadow(color: .black.opacity(isLifted ? 0.5 : 0), radius: 8, y: 4)
        .padding(.vertical, 4)
        .offset(x: Double(c.start) * cell + (shift / cell).rounded() * cell)
        .onTapGesture { model.selectedClipID = clip.id }
        .modifier(HoldToMove(model: model, cell: cell, shift: $shift, isLifted: $isLifted, move: { by in
            model.selectedClipID = clip.id
            model.editClip(clip.id, "Move Sound") { $0.start = max(0, $0.start + by) }
        }, menu: {
            model.selectedClipID = clip.id
            showsMenu = true
        }))
        .confirmationDialog(clip.name, isPresented: $showsMenu, titleVisibility: .visible) {
            Button("Split at Playhead") { model.splitClip() }
            Button("Delete Sound", role: .destructive) { model.deleteClip(clip.id) }
        }
        .accessibilityElement()
        .accessibilityLabel("Sound \(clip.name), starts at frame \(clip.start + 1)")
        .accessibilityAddTraits(isPicked ? [.isButton, .isSelected] : .isButton)
    }

    private func grip(start: Bool) -> some View {
        let fps = model.document.fps
        return Capsule().fill(Theme.accent).frame(width: 4, height: 20)
            .frame(width: 22, height: TimelineTracks.row - 8)
            .contentShape(Rectangle())
            .highPriorityGesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged {
                    model.isTimelineBusy = true
                    let by = Int((Double($0.translation.width) / cell).rounded())
                    var c = clip
                    if start { c.trimStart(to: clip.start + by, fps: fps) } else { c.trimEnd(to: clip.end(fps) + by, fps: fps) }
                    trimmed = c
                }
                .onEnded { _ in
                    model.isTimelineBusy = false
                    if let t = trimmed, t != clip { model.editClip(clip.id, "Trim Sound") { $0 = t } }
                    trimmed = nil
                })
    }
}
