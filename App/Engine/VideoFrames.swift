import AVFoundation
import CoreTransferable
import UniformTypeIdentifiers

/// A video picked from Photos, copied somewhere it can be read.
struct PickedVideo: Transferable, Identifiable {
    var url: URL
    var name: String
    var id: URL { url }

    static func copy(_ source: URL) throws -> PickedVideo {
        let to = FileManager.default.temporaryDirectory.appendingPathComponent("Video-\(UUID().uuidString)").appendingPathExtension(source.pathExtension.isEmpty ? "mov" : source.pathExtension)
        try FileManager.default.copyItem(at: source, to: to)
        return PickedVideo(url: to, name: source.deletingPathExtension().lastPathComponent)
    }
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try copy($0.file) }
    }
}

/// Reads pictures and sound out of a video.
enum VideoFrames {
    enum Problem: LocalizedError {
        case unreadable, empty
        var errorDescription: String? {
            switch self {
            case .unreadable: return "That video couldn't be read. It may be protected or in a format iPadOS can't play."
            case .empty: return "No pictures could be read from that part of the video."
            }
        }
    }
    struct Info: Equatable { var seconds: Double; var hasSound: Bool }

    static func info(_ url: URL) async throws -> Info {
        let asset = AVURLAsset(url: url)
        do {
            guard try await !asset.loadTracks(withMediaType: .video).isEmpty else { throw Problem.unreadable }
            let seconds = try await asset.load(.duration).seconds
            guard seconds.isFinite, seconds > 0 else { throw Problem.unreadable }
            return Info(seconds: seconds, hasSound: try await !asset.loadTracks(withMediaType: .audio).isEmpty)
        } catch { throw Problem.unreadable }
    }

    static func maker(_ url: URL, side: Int, exact: Bool) -> AVAssetImageGenerator {
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width: side, height: side)
        if exact { g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero }
        return g
    }

    /// One compressed picture for each time. A frame that can't be read repeats the one before.
    static func read(_ url: URL, at times: [Double], side: Int, progress: (Double) -> Void) async throws -> [Data] {
        let g = maker(url, side: side, exact: true)
        var found: [Data?] = Array(repeating: nil, count: times.count), done = 0
        // Results name the time they were asked for, and may arrive in any order.
        let asked = times.map { CMTime(seconds: $0, preferredTimescale: 60_000) }
        let places = Dictionary(asked.enumerated().map { ($1.value, $0) }, uniquingKeysWith: { a, _ in a })
        for await r in g.images(for: asked) {
            try Task.checkCancellation()
            if case .success(let requested, let image, _) = r, let n = places[requested.value] { found[n] = PixelImage.jpeg(image, quality: 0.8) }
            done += 1
            progress(Double(done) / Double(times.count))
        }
        guard let first = found.first(where: { $0 != nil }) ?? nil else { throw Problem.empty }
        var last = first
        return found.map { d in if let d { last = d }; return last }
    }

    /// The video's sound, or part of it, as a sound file.
    static func sound(_ url: URL, from start: Double, seconds: Double) async throws -> URL {
        guard let e = AVAssetExportSession(asset: AVURLAsset(url: url), presetName: AVAssetExportPresetAppleM4A) else { throw Problem.unreadable }
        let to = FileManager.default.temporaryDirectory.appendingPathComponent("Sound-\(UUID().uuidString).m4a")
        e.outputURL = to
        e.outputFileType = .m4a
        e.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 60_000), duration: CMTime(seconds: seconds, preferredTimescale: 60_000))
        await e.export()
        guard e.status == .completed else { throw Problem.unreadable }
        return to
    }
}

extension StudioModel {
    /// Adds part of a video under the active layer, a picture for every `step` frames, starting at the playhead.
    func addVideo(_ video: PickedVideo, from start: Double, seconds: Double, step: Int, withSound: Bool) {
        let fps = Double(document.fps), step = max(1, step), frames = max(1, Int((seconds * fps).rounded())), at = currentFrame
        let times = stride(from: 0, to: frames, by: step).map { start + (Double($0) + 0.5) / fps }
        let side = min(1600, max(document.width, document.height)), url = video.url
        work("Reading the video") { report in
            let pictures = try await VideoFrames.read(url, at: times, side: side) { report($0 * (withSound ? 0.95 : 1)) }
            let sound = withSound ? try? await VideoFrames.sound(url, from: start, seconds: seconds) : nil
            return (pictures, sound)
        } then: { [weak self] pictures, sound in
            guard let self else { return }
            var layer = AnimLayer(name: video.name.isEmpty || UUID(uuidString: video.name) != nil ? "Video" : video.name)
            layer.kind = .video
            layer.isGuide = true
            layer.opacity = 0.55
            var ids: [UUID] = []
            for (n, d) in pictures.enumerated() {
                // A picture that didn't change is just held longer.
                if let last = ids.last, n > 0, d == pictures[n - 1] { _ = last; layer.exposures[layer.exposures.count - 1].length = min(frames, (n + 1) * step) - (layer.exposures.last!.start - at); continue }
                let id = UUID()
                renderer.setTiles([.photo: d], for: id)
                ids.append(id)
                layer.exposures.append(Exposure(drawing: id, start: at + n * step, length: min(step, frames - n * step)))
            }
            let index = activeLayerIndex ?? 0
            edit("Add Video") { $0.layers.insert(layer, at: index) }
            refreshThumbnails(Set(ids))
            show("The video is under “\(activeLayer?.name ?? "your layer")”, ready to draw over. It stays out of the finished film.")
            if let sound {
                Task {
                    await self.importSound(sound, name: layer.name, at: at)
                    try? FileManager.default.removeItem(at: sound)
                }
            } else if withSound { show("The video was added, but its sound couldn't be read.") }
            try? FileManager.default.removeItem(at: url)
        }
    }
}
