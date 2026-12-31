import AVFoundation
import ImageIO
import UniformTypeIdentifiers

struct ExportOptions {
    enum Format: String, CaseIterable, Identifiable {
        case mp4, mov, gif, apng, sequence, still, jpeg, svg
        var id: String { rawValue }
        var title: String {
            switch self {
            case .mp4: return "MP4 video"
            case .mov: return "MOV video with transparency"
            case .gif: return "Animated GIF"
            case .apng: return "Animated PNG"
            case .sequence: return "PNG sequence"
            case .still: return "PNG of this frame"
            case .jpeg: return "JPEG of this frame"
            case .svg: return "SVG of this frame, vector layers only"
            }
        }
        /// MP4 and JPEG have no alpha channel.
        var allowsTransparency: Bool { self != .mp4 && self != .jpeg }
        var hasSound: Bool { self == .mp4 || self == .mov }
        var isOneFrame: Bool { self == .still || self == .jpeg || self == .svg }
    }
    var format: Format = .mp4
    var scale = 1.0
    var transparent = false
    /// Repeats the range, which suits short cycles.
    var repeats = 1
    var includesSound = true
}

enum ExportError: LocalizedError {
    case failed(String)
    var errorDescription: String? {
        if case .failed(let why) = self { return why }
        return nil
    }
}

/// Renders the film one frame at a time, giving the interface a turn between frames.
@MainActor
struct Exporter {
    let renderer: Renderer
    /// Guide layers never reach the finished film.
    let document: AnimDocument
    let currentFrame: Int
    let options: ExportOptions
    var sounds: [String: Sound] = [:]
    /// Set to export the whole film instead of one scene.
    var reel: FilmReel?

    init(renderer: Renderer, document: AnimDocument, currentFrame: Int, options: ExportOptions, sounds: [String: Sound] = [:], reel: FilmReel? = nil) {
        self.renderer = renderer
        self.document = document.withoutGuides
        self.currentFrame = currentFrame
        self.options = options
        self.sounds = sounds
        self.reel = reel
    }

    /// Video encoders need even dimensions.
    var outputSize: (w: Int, h: Int) {
        let full = (w: reel?.width ?? document.outputWidth, h: reel?.height ?? document.outputHeight)
        var w = max(2, Int((Double(full.w) * options.scale).rounded())), h = max(2, Int((Double(full.h) * options.scale).rounded()))
        if options.format == .mp4 || options.format == .mov { w -= w % 2; h -= h % 2 }
        return (w, h)
    }

    /// Returns the files to share: one file, or a folder for a sequence.
    func run(progress: @escaping (Double) -> Void) async throws -> URL {
        let range = document.activeRange
        var frames = reel.map { Array(0..<$0.plan.total) } ?? Array(range.first...range.last)
        if options.format.isOneFrame { frames = [currentFrame] }
        else if options.repeats > 1 { frames = Array(repeating: frames, count: options.repeats).flatMap { $0 } }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        let clean = String(document.name.unicodeScalars.filter { allowed.contains($0) }.map(Character.init)).trimmingCharacters(in: .whitespaces)
        let base = folder.appendingPathComponent(clean.isEmpty ? "Animation" : clean)

        do {
            switch options.format {
            case .mp4, .mov: return try await video(frames, base, progress)
            case .gif: return try await animated(frames, base.appendingPathExtension("gif"), .gif, progress)
            case .apng: return try await animated(frames, base.appendingPathExtension("png"), .png, progress)
            case .still:
                let url = base.appendingPathExtension("png")
                try writePNG(try await image(frames[0]), url)
                return url
            case .jpeg:
                let url = base.appendingPathExtension("jpg")
                try write(try await image(frames[0]), url, .jpeg, [kCGImageDestinationLossyCompressionQuality: 0.92])
                return url
            case .svg:
                let url = base.appendingPathExtension("svg")
                try SVG.export(document, frame: currentFrame, background: !isTransparent).write(to: url, atomically: true, encoding: .utf8)
                return url
            case .sequence:
                try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
                for (i, f) in frames.enumerated() {
                    try writePNG(try await image(f), base.appendingPathComponent(String(format: "frame_%04d.png", i + 1)))
                    try await pause(i, frames.count, progress)
                }
                return base
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    private func pause(_ i: Int, _ count: Int, _ progress: (Double) -> Void) async throws {
        progress(Double(i + 1) / Double(count))
        await Task.yield()
        try Task.checkCancellation()
    }

    private var isTransparent: Bool { options.transparent && options.format.allowsTransparency }

    private func fullImage(_ frame: Int) async throws -> CGImage {
        if let reel {
            try await reel.prepare(frame)
            return try reel.image(frame, transparent: isTransparent)
        }
        var doc = document
        doc.transparentBackground = isTransparent
        guard let full = renderer.image(doc, frame: frame) else { throw ExportError.failed("Frame \(frame + 1) could not be rendered.") }
        return full
    }

    private func image(_ frame: Int) async throws -> CGImage {
        let full = try await fullImage(frame)
        let (w, h) = outputSize
        if full.width == w && full.height == h { return full }
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: PixelImage.space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ExportError.failed("Not enough memory to resize the film.") }
        c.interpolationQuality = .high
        c.draw(full, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let small = c.makeImage() else { throw ExportError.failed("Not enough memory to resize the film.") }
        return small
    }

    private func writePNG(_ image: CGImage, _ url: URL) throws { try write(image, url, .png) }
    private func write(_ image: CGImage, _ url: URL, _ type: UTType, _ options: [CFString: Any] = [:]) throws {
        guard let d = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { throw ExportError.failed("The picture could not be created.") }
        CGImageDestinationAddImage(d, image, options as CFDictionary)
        guard CGImageDestinationFinalize(d) else { throw ExportError.failed("The picture could not be written.") }
    }

    private func animated(_ frames: [Int], _ url: URL, _ type: UTType, _ progress: (Double) -> Void) async throws -> URL {
        guard let d = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, frames.count, nil) else { throw ExportError.failed("The file could not be created.") }
        let gif = type == .gif
        let loop: [CFString: Any] = gif ? [kCGImagePropertyGIFLoopCount: 0] : [kCGImagePropertyAPNGLoopCount: 0]
        CGImageDestinationSetProperties(d, [(gif ? kCGImagePropertyGIFDictionary : kCGImagePropertyPNGDictionary): loop] as CFDictionary)
        // GIF times are whole hundredths of a second, so carry the rounding error
        // from frame to frame to keep the overall speed right.
        var owed = 0.0
        for (i, f) in frames.enumerated() {
            owed += 1 / Double(document.fps)
            let delay = gif ? max(0.02, (owed * 100).rounded() / 100) : owed
            owed -= delay
            let time: [CFString: Any] = gif ? [kCGImagePropertyGIFUnclampedDelayTime: delay, kCGImagePropertyGIFDelayTime: delay]
                                            : [kCGImagePropertyAPNGUnclampedDelayTime: delay, kCGImagePropertyAPNGDelayTime: delay]
            CGImageDestinationAddImage(d, try await image(f), [(gif ? kCGImagePropertyGIFDictionary : kCGImagePropertyPNGDictionary): time] as CFDictionary)
            try await pause(i, frames.count, progress)
        }
        guard CGImageDestinationFinalize(d) else { throw ExportError.failed("The file could not be written.") }
        return url
    }

    private func video(_ frames: [Int], _ base: URL, _ progress: (Double) -> Void) async throws -> URL {
        let mov = options.format == .mov
        let url = base.appendingPathExtension(mov ? "mov" : "mp4")
        let (w, h) = outputSize
        let writer = try AVAssetWriter(outputURL: url, fileType: mov ? .mov : .mp4)
        var settings: [String: Any] = [
            AVVideoCodecKey: mov ? AVVideoCodecType.hevcWithAlpha : AVVideoCodecType.h264,
            AVVideoWidthKey: w, AVVideoHeightKey: h,
        ]
        if !mov {
            // Line art needs a generous bit rate to stay clean.
            settings[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: max(4_000_000, Int(Double(w * h * document.fps) * 0.25))]
            settings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ]
        }
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw ExportError.failed("This iPad can't encode video at \(w) × \(h). Try a smaller size.")
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
        ])
        writer.add(input)
        var sound: SoundTrackWriter?
        if options.includesSound, let reel {
            if let mix = try await reel.sound() { sound = SoundTrackWriter(left: mix.left, right: mix.right, repeats: options.repeats) }
            if let s = sound, writer.canAdd(s.input) { writer.add(s.input) } else { sound = nil }
        } else if options.includesSound && document.audioTracks.contains(where: { !$0.isMuted && !$0.clips.isEmpty }) {
            let range = document.activeRange, fps = Double(document.fps), tracks = document.audioTracks, sounds = sounds, rate = document.fps
            let mix = await Task.detached(priority: .userInitiated) {
                AudioMixer.mix(tracks, sounds: sounds, fps: rate, from: Double(range.first) / fps, duration: Double(range.count) / fps)
            }.value
            sound = SoundTrackWriter(left: mix.left, right: mix.right, repeats: options.repeats)
            if let s = sound, writer.canAdd(s.input) { writer.add(s.input) } else { sound = nil }
        }
        guard writer.startWriting() else { throw ExportError.failed(writer.error?.localizedDescription ?? "The video could not be started.") }
        writer.startSession(atSourceTime: .zero)
        do {
            for (i, f) in frames.enumerated() {
                // Keep sound about a second ahead; the writer stalls if either side falls behind.
                try sound?.write(until: Double(i) / Double(document.fps) + 1)
                while !input.isReadyForMoreMediaData {
                    guard writer.status == .writing else { break }
                    try sound?.write(until: Double(i) / Double(document.fps) + 3)
                    try await Task.sleep(for: .milliseconds(5))
                }
                guard writer.status == .writing, let pool = adaptor.pixelBufferPool else {
                    throw ExportError.failed(writer.error?.localizedDescription ?? "The video encoder stopped.")
                }
                var made: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
                guard let buffer = made else { throw ExportError.failed("Not enough memory to encode the film.") }
                try draw(try await image(f), into: buffer, w, h)
                guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(document.fps))) else {
                    throw ExportError.failed(writer.error?.localizedDescription ?? "The video encoder stopped.")
                }
                try await pause(i, frames.count, progress)
            }
            input.markAsFinished()
            while let s = sound, !s.isDone {
                try sound?.write(until: .infinity)
                guard writer.status == .writing else { throw ExportError.failed(writer.error?.localizedDescription ?? "The video encoder stopped.") }
                try await Task.sleep(for: .milliseconds(5))
            }
        } catch {
            writer.cancelWriting()
            throw error
        }
        // Gives the last drawing its full time on screen.
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames.count), timescale: CMTimeScale(document.fps)))
        await writer.finishWriting()
        guard writer.status == .completed else { throw ExportError.failed(writer.error?.localizedDescription ?? "The video could not be finished.") }
        return url
    }

    private func draw(_ image: CGImage, into buffer: CVPixelBuffer, _ w: Int, _ h: Int) throws {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let c = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: w, height: h, bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: PixelImage.space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else {
            throw ExportError.failed("Not enough memory to encode the film.")
        }
        c.clear(CGRect(x: 0, y: 0, width: w, height: h))
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
}
