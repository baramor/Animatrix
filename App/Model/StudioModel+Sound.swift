import SwiftUI

/// Sound clips, recording and lip-sync.
extension StudioModel {
    var hasSound: Bool { document.audioTracks.contains { !$0.clips.isEmpty } }

    var selectedClip: AudioClip? { selectedClipID.flatMap { id in document.audioTracks.flatMap(\.clips).first { $0.id == id } } }

    func loadSounds() {
        for file in document.audioFiles where sounds[file] == nil {
            let url = store.audioURL(document.id, file)
            Task { [weak self] in
                let sound = await Task.detached(priority: .userInitiated) { try? SoundReader.read(url) }.value
                guard let self else { return }
                if let sound {
                    sounds[file] = sound
                    soundPlayer.prepare(document, sounds)
                } else { show("A sound in this film could not be read.") }
            }
        }
    }

    /// Copies a sound into the film at a frame, on a track of its own.
    func importSound(_ url: URL, name: String? = nil, at frame: Int? = nil) async {
        isLoadingSound = true
        defer { isLoadingSound = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let start = frame ?? currentFrame
        do {
            let sound = try await Task.detached(priority: .userInitiated) { try SoundReader.read(url) }.value
            let file = try store.addAudio(url, to: document.id)
            sounds[file] = sound
            let title = name ?? url.deletingPathExtension().lastPathComponent
            let clip = AudioClip(name: title, file: file, start: start, duration: sound.duration, fileDuration: sound.duration)
            editAudio("Add Sound") { $0.append(AudioTrack(name: title, clips: [clip])) }
            selectedClipID = clip.id
        } catch { show(error.localizedDescription) }
    }

    func editAudio(_ name: String, live: Bool = false, _ change: (inout [AudioTrack]) -> Void) {
        func apply(_ doc: inout AnimDocument) {
            var tracks = doc.audioTracks
            change(&tracks)
            tracks.removeAll { $0.clips.isEmpty }
            doc.audio = tracks.isEmpty ? nil : tracks
        }
        if live { editLive(apply) } else { edit(name, apply) }
        soundPlayer.prepare(document, sounds)
    }

    func editClip(_ id: UUID, _ name: String, live: Bool = false, _ change: (inout AudioClip) -> Void) {
        editAudio(name, live: live) { tracks in
            for t in tracks.indices { for c in tracks[t].clips.indices where tracks[t].clips[c].id == id { change(&tracks[t].clips[c]) } }
        }
    }

    func splitClip() {
        guard let clip = selectedClip else { return }
        guard clip.start < currentFrame, currentFrame < clip.end(document.fps) else { show("Move the playhead over the sound to split it."); return }
        let frame = currentFrame, fps = document.fps
        editAudio("Split Sound") { tracks in
            for t in tracks.indices {
                guard let c = tracks[t].clips.firstIndex(where: { $0.id == clip.id }) else { continue }
                if let tail = tracks[t].clips[c].split(at: frame, fps: fps) { tracks[t].clips.insert(tail, at: c + 1) }
            }
        }
    }

    func deleteClip(_ id: UUID) {
        editAudio("Delete Sound") { tracks in for t in tracks.indices { tracks[t].clips.removeAll { $0.id == id } } }
        if selectedClipID == id { selectedClipID = nil }
    }

    func deleteTrack(_ id: UUID) {
        editAudio("Delete Sound") { $0.removeAll { $0.id == id } }
        if currentFrame >= document.frameCount { go(to: document.frameCount - 1) }
    }

    // MARK: Recording

    func toggleRecording() {
        if isRecording { finishRecording(); return }
        stop()
        Task {
            do {
                try await recorder.start()
                recordingStart = currentFrame
                isRecording = true
                // Run the picture along with it, silently, so lines can be read to the film.
                if document.activeRange.count > 1 { play(silently: true) }
            } catch { show(error.localizedDescription) }
        }
    }

    func finishRecording() {
        guard isRecording else { return }
        isRecording = false
        stop()
        guard let url = recorder.stop() else { return }
        let start = recordingStart
        Task {
            await importSound(url, name: "Recording", at: start)
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: Lip-sync

    /// Adds a vector layer with a starter drawing for every mouth shape. Returns its id.
    @discardableResult
    func addMouthLayer(_ marks: [MouthMark]? = nil, from: Int? = nil, to end: Int? = nil) -> UUID {
        let start = from ?? currentFrame, stop = end ?? start + max(1, newDrawingLength)
        let w = Double(document.width), h = Double(document.height)
        var layer = AnimLayer(name: "Mouth")
        layer.kind = .vector
        var chart: [String: UUID] = [:], art: [UUID: VectorArt] = [:]
        for m in Mouth.allCases {
            let id = UUID()
            chart[m.rawValue] = id
            art[id] = MouthArt.make(m, x: w / 2, y: h * 0.6, size: min(w, h) * 0.3)
        }
        layer.mouths = chart
        layer.setMouths(marks ?? [MouthMark(frame: start, mouth: .rest)], from: start, to: stop)
        edit(marks == nil ? "Add Mouth Layer" : "Lip-Sync") {
            $0.vectors.merge(art) { $1 }
            $0.layers.append(layer)
        }
        activate(layer.id)
        return layer.id
    }

    /// Listens to a clip and lays out mouth shapes for it, on the active mouth layer or a new one.
    func suggestMouths(for clip: AudioClip, words: String) async {
        guard let sound = sounds[clip.file] else { show("That sound is still loading."); return }
        isListening = true
        defer { isListening = false }
        let fps = document.fps
        let marks = await Task.detached(priority: .userInitiated) { LipSync.suggest(sound, clip: clip, fps: fps, words: words) }.value
        guard marks.contains(where: { $0.mouth != .rest }) else { show("No speech was found in that sound."); return }
        let end = clip.end(fps)
        if let i = activeLayerIndex, document.layers[i].mouths != nil {
            guard !document.isLocked(document.layers[i]) else { show("“\(document.layers[i].name)” is locked."); return }
            edit("Lip-Sync") { $0.layers[i].setMouths(marks, from: clip.start, to: end) }
        } else {
            addMouthLayer(marks, from: clip.start, to: end)
        }
        show("Added \(marks.count) mouth shapes. Change any of them by hand.")
    }

    func setMouth(_ m: Mouth) {
        guard let i = activeLayerIndex, document.layers[i].mouths != nil else { return }
        if document.isLocked(document.layers[i]) { show("“\(document.layers[i].name)” is locked."); return }
        stop()
        let frame = currentFrame, length = newDrawingLength
        edit("Mouth Shape") { $0.layers[i].setMouth(m, at: frame, defaultLength: length) }
    }

    /// Makes the drawing under the playhead stand for a mouth shape everywhere that shape is used.
    func useCurrentDrawing(as m: Mouth) {
        guard let i = activeLayerIndex, let e = activeExposure else { show("Move the playhead onto a drawing first."); return }
        edit("Set Mouth Drawing") { doc in
            var chart = doc.layers[i].mouths ?? [:]
            let old = chart[m.rawValue]
            // One drawing stands for one shape.
            chart = chart.filter { $0.value != e.drawing }
            chart[m.rawValue] = e.drawing
            doc.layers[i].mouths = chart
            for n in doc.layers[i].exposures.indices where doc.layers[i].exposures[n].drawing == old { doc.layers[i].exposures[n].drawing = e.drawing }
        }
        show("This drawing is now the \(m.title) mouth.")
    }
}
