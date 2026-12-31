import AVFoundation
import QuartzCore

enum SoundError: LocalizedError {
    case unreadable, tooLong, microphone
    var errorDescription: String? {
        switch self {
        case .unreadable: return "That sound file couldn't be read."
        case .tooLong: return "Sounds can be up to 10 minutes long."
        case .microphone: return "Animatrix can't use the microphone. You can allow it in the Settings app under Privacy."
        }
    }
}

enum SoundReader {
    static let longest = 600.0

    /// Decodes any audio file iPadOS understands to 44.1 kHz.
    static func read(_ url: URL) throws -> Sound {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { throw SoundError.unreadable }
        guard Double(file.length) / file.processingFormat.sampleRate <= longest else { throw SoundError.tooLong }
        let channels = min(2, file.processingFormat.channelCount)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Sound.rate, channels: channels),
              let converter = AVAudioConverter(from: file.processingFormat, to: format) else { throw SoundError.unreadable }
        var left: [Int16] = [], right: [Int16] = []
        func keep(_ b: AVAudioPCMBuffer) {
            guard let d = b.floatChannelData else { return }
            func pack(_ p: UnsafeMutablePointer<Float>, _ out: inout [Int16]) {
                for i in 0..<Int(b.frameLength) { out.append(Int16(max(-1, min(1, p[i])) * 32767)) }
            }
            pack(d[0], &left)
            if channels == 2 { pack(d[1], &right) }
        }
        while true {
            guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32768) else { throw SoundError.unreadable }
            var problem: NSError?
            let status = converter.convert(to: out, error: &problem) { count, state in
                guard file.framePosition < file.length, let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: max(count, 4096)),
                      (try? file.read(into: input)) != nil, input.frameLength > 0 else {
                    state.pointee = .endOfStream
                    return nil
                }
                state.pointee = .haveData
                return input
            }
            if problem != nil || status == .error { throw SoundError.unreadable }
            keep(out)
            if status == .endOfStream || (status == .inputRanDry && out.frameLength == 0) { break }
        }
        guard !left.isEmpty else { throw SoundError.unreadable }
        return Sound(left: left, right: right)
    }
}

/// Plays the film's mixed sound in step with the picture.
@MainActor
final class SoundPlayer {
    struct Key: Equatable {
        var tracks: [AudioTrack]
        var fps: Int
        var frames: Int
        /// Files decoded so far, so the mix is redone as sounds finish loading.
        var loaded: Set<String>
    }

    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    /// Slower and faster playback go through a stretcher that keeps the pitch.
    private var stretched = AVAudioPlayerNode()
    private var stretcher = AVAudioUnitTimePitch()
    private(set) var isStretching = false
    private let format = AVAudioFormat(standardFormatWithSampleRate: Sound.rate, channels: 2)!
    private var isWired = false
    private var mix: (key: Key, left: [Float], right: [Float])?
    private var task: Task<Void, Never>?

    private func key(_ doc: AnimDocument, _ sounds: [String: Sound]) -> Key {
        Key(tracks: doc.audioTracks, fps: doc.fps, frames: doc.frameCount, loaded: Set(sounds.keys))
    }

    /// Mixes in the background so pressing Play is instant.
    func prepare(_ doc: AnimDocument, _ sounds: [String: Sound]) {
        let key = key(doc, sounds)
        guard mix?.key != key else { return }
        task?.cancel()
        task = Task { [weak self] in
            // Wait out a drag before doing the work.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let made = await Task.detached(priority: .userInitiated) {
                AudioMixer.mix(key.tracks, sounds: sounds, fps: key.fps, from: 0, duration: Double(key.frames) / Double(key.fps))
            }.value
            if !Task.isCancelled { self?.mix = (key, made.left, made.right) }
        }
    }

    private func mixNow(_ doc: AnimDocument, _ sounds: [String: Sound]) {
        let key = key(doc, sounds)
        guard mix?.key != key else { return }
        task?.cancel()
        let made = AudioMixer.mix(key.tracks, sounds: sounds, fps: key.fps, from: 0, duration: Double(key.frames) / Double(key.fps))
        mix = (key, made.left, made.right)
    }

    private func buffer(_ range: Range<Int>) -> AVAudioPCMBuffer? {
        guard let mix else { return nil }
        let r = range.clamped(to: 0..<mix.left.count)
        guard !r.isEmpty, let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(r.count)), let d = b.floatChannelData else { return nil }
        b.frameLength = AVAudioFrameCount(r.count)
        mix.left.withUnsafeBufferPointer { d[0].update(from: $0.baseAddress! + r.lowerBound, count: r.count) }
        mix.right.withUnsafeBufferPointer { d[1].update(from: $0.baseAddress! + r.lowerBound, count: r.count) }
        return b
    }

    /// Runs audio calls that may raise if the hardware changes at the wrong moment.
    private func guarded(_ work: () -> Void) -> Bool {
        guard let problem = AXRunGuarded(work) else { return true }
        print("Sound: \(problem)")
        // Rebuild from scratch next time rather than trust a half-started engine.
        engine = AVAudioEngine()
        player = AVAudioPlayerNode()
        stretched = AVAudioPlayerNode()
        stretcher = AVAudioUnitTimePitch()
        isWired = false
        return false
    }

    private func start() -> Bool {
        let session = AVAudioSession.sharedInstance()
        if session.category != .playback { try? session.setCategory(.playback) }
        try? session.setActive(true)
        let isReady = guarded {
            // With no output at all, connecting to it would raise.
            guard engine.outputNode.outputFormat(forBus: 0).sampleRate > 0 else { return }
            if !isWired {
                engine.attach(player)
                engine.connect(player, to: engine.mainMixerNode, format: format)
                engine.attach(stretched)
                engine.attach(stretcher)
                engine.connect(stretched, to: stretcher, format: format)
                engine.connect(stretcher, to: engine.mainMixerNode, format: format)
                isWired = true
            }
            if !engine.isRunning { engine.prepare(); try? engine.start() }
        }
        return isReady && isWired && engine.isRunning
    }

    private func sample(_ frame: Int, _ fps: Int) -> Int { Int((Double(frame) / Double(fps) * Sound.rate).rounded()) }

    /// Starts sound and returns the moment, on the screen's clock, when it will be heard.
    func play(_ doc: AnimDocument, _ sounds: [String: Sound], range: FrameRange, from frame: Int, loops: Bool, speed: Double = 1) -> Double? {
        guard doc.audioTracks.contains(where: { !$0.isMuted && !$0.clips.isEmpty }) else { return nil }
        mixNow(doc, sounds)
        let a = sample(range.first, doc.fps), b = sample(range.last + 1, doc.fps), at = sample(frame, doc.fps)
        guard start(), let first = buffer(at..<b) else { return nil }
        let whole = loops ? buffer(a..<b) : nil
        var when = 0.0
        let isPlaying = guarded {
            player.stop()
            stretched.stop()
            isStretching = speed != 1
            let node = isStretching ? stretched : player
            if isStretching {
                stretcher.reset()
                stretcher.rate = Float(speed)
            }
            node.scheduleBuffer(first)
            if let whole { node.scheduleBuffer(whole, at: nil, options: .loops) }
            guard engine.isRunning else { return }
            if isStretching {
                // The stretcher has a clock of its own, so start now and allow for the time it takes to get going.
                node.play()
                when = CACurrentMediaTime() + AVAudioSession.sharedInstance().ioBufferDuration + stretcher.latency
            } else {
                when = CACurrentMediaTime() + 0.06
                node.play(at: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: when)))
            }
        }
        guard isPlaying, when > 0 else { return nil }
        // Wireless headphones can lag a good fraction of a second; the picture waits for them.
        return when + AVAudioSession.sharedInstance().outputLatency
    }

    /// A blip of sound at one frame, for finding a moment by ear.
    func scrub(_ doc: AnimDocument, _ sounds: [String: Sound], frame: Int) {
        guard !doc.audioTracks.isEmpty, let mix, mix.key == key(doc, sounds), start() else { return }
        let a = sample(frame, doc.fps), n = max(sample(1, doc.fps), Int(Sound.rate * 0.07))
        guard let b = buffer(a..<a + n), let d = b.floatChannelData else { return }
        // Soften both ends so it doesn't click.
        let count = Int(b.frameLength), ramp = min(200, count / 2)
        for i in 0..<ramp {
            let g = Float(i) / Float(ramp)
            for c in 0..<2 { d[c][i] *= g; d[c][count - 1 - i] *= g }
        }
        _ = guarded {
            stretched.stop()
            player.stop()
            player.scheduleBuffer(b)
            if engine.isRunning { player.play() }
        }
    }

    func stop() { if isWired { _ = guarded { player.stop(); stretched.stop() } } }

    /// Seconds of the film's sound used up since Play, for checking it keeps step.
    var progress: Double? {
        let node = isStretching ? stretched : player
        guard isWired, node.isPlaying, let now = node.lastRenderTime, now.isSampleTimeValid, let t = node.playerTime(forNodeTime: now) else { return nil }
        return Double(t.sampleTime) / t.sampleRate
    }

    func shutDown() {
        task?.cancel()
        stop()
        _ = guarded { engine.stop() }
    }
}

/// Records the microphone to a temporary file.
@MainActor
final class VoiceRecorder {
    private var recorder: AVAudioRecorder?

    func start() async throws {
        guard await AVAudioApplication.requestRecordPermission() else { throw SoundError.microphone }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, options: [.defaultToSpeaker])
        try session.setActive(true)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Recording-\(UUID().uuidString).caf")
        let r = try AVAudioRecorder(url: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Sound.rate, AVNumberOfChannelsKey: 1,
                                                         AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false])
        r.isMeteringEnabled = true
        guard r.record(forDuration: SoundReader.longest) else { throw SoundError.microphone }
        recorder = r
    }

    /// 0...1
    var level: Double {
        guard let recorder else { return 0 }
        recorder.updateMeters()
        return max(0, min(1, Double(recorder.averagePower(forChannel: 0) + 50) / 50))
    }

    func stop() -> URL? {
        guard let r = recorder else { return nil }
        recorder = nil
        r.stop()
        return r.url
    }
}

/// Feeds mixed sound to a video file a little ahead of the picture.
struct SoundTrackWriter {
    let input: AVAssetWriterInput
    private let samples: [Int16]
    private let format: CMAudioFormatDescription
    private var next = 0
    private var isClosed = false

    static let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Sound.rate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000]

    init?(left: [Float], right: [Float], repeats: Int) {
        var d = AudioStreamBasicDescription(mSampleRate: Sound.rate, mFormatID: kAudioFormatLinearPCM,
                                            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                                            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)
        var f: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &d, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &f)
        guard let f, !left.isEmpty else { return nil }
        format = f
        var s = [Int16]()
        s.reserveCapacity(left.count * 2 * repeats)
        for _ in 0..<max(1, repeats) {
            for i in left.indices { s.append(Int16(max(-1, min(1, left[i])) * 32767)); s.append(Int16(max(-1, min(1, right[i])) * 32767)) }
        }
        samples = s
        input = AVAssetWriterInput(mediaType: .audio, outputSettings: Self.settings)
        input.expectsMediaDataInRealTime = false
    }

    var isDone: Bool { next >= samples.count / 2 }

    /// Appends sound up to a moment in seconds, as long as the writer wants more.
    mutating func write(until seconds: Double) throws {
        // Limit in seconds first: a huge time would overflow as a sample count.
        let total = samples.count / 2
        let end = Int(min(Double(total), max(0, seconds) * Sound.rate))
        while next < end && input.isReadyForMoreMediaData {
            let n = min(8192, end - next), bytes = n * 4
            var block: CMBlockBuffer?
            var made: CMSampleBuffer?
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil,
                                               offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
            guard let block else { throw ExportError.failed("Not enough memory to add the sound.") }
            samples.withUnsafeBufferPointer { p in
                _ = CMBlockBufferReplaceDataBytes(with: p.baseAddress! + next * 2, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes)
            }
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: n,
                                                                 presentationTimeStamp: CMTime(value: CMTimeValue(next), timescale: CMTimeScale(Sound.rate)),
                                                                 packetDescriptions: nil, sampleBufferOut: &made)
            guard let made, input.append(made) else { throw ExportError.failed("The sound could not be added to the video.") }
            next += n
        }
        // Say so as soon as the sound ends, or the writer holds the picture back waiting for more.
        if isDone && !isClosed {
            isClosed = true
            input.markAsFinished()
        }
    }
}
