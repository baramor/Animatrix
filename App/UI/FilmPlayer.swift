import AVFoundation
import SwiftUI

/// Plays the finished film: every scene in order, with changes and sound.
@MainActor
@Observable
final class FilmPlayback {
    let reel: FilmReel
    private(set) var image: CGImage?
    private(set) var frame = 0
    private(set) var isPlaying = false
    private(set) var isReady = false
    private(set) var problem: String?
    @ObservationIgnored private var audio: AVAudioPlayer?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(_ reel: FilmReel) { self.reel = reel }

    func load(from start: Int) async {
        do {
            if let mix = try await reel.sound() {
                try? AVAudioSession.sharedInstance().setCategory(.playback)
                try? AVAudioSession.sharedInstance().setActive(true)
                let data = await Task.detached { Self.wave(mix.left, mix.right) }.value
                audio = try? AVAudioPlayer(data: data)
                audio?.prepareToPlay()
            }
            try await show(start)
            isReady = true
            play()
        } catch is CancellationError {} catch { problem = error.localizedDescription }
    }

    private func show(_ f: Int) async throws {
        try await reel.prepare(f)
        image = try reel.image(f, transparent: false)
        frame = f
    }

    func toggle() { isPlaying ? pause() : play() }

    private func play() {
        guard !isPlaying, isReady else { return }
        let fps = Double(reel.film.fps), total = reel.plan.total
        let first = frame >= total - 1 ? 0 : frame
        let start = Double(first) / fps
        audio?.currentTime = start
        // With no speaker to play on, keep time by the clock.
        let hears = audio?.play() == true
        let began = CACurrentMediaTime() - start
        isPlaying = true
        task?.cancel()
        task = Task { [weak self] in
            var shown = -1
            while !Task.isCancelled {
                guard let self else { return }
                var now = CACurrentMediaTime() - began
                if hears, let audio, audio.isPlaying { now = audio.currentTime }
                let f = Int(now * fps + 0.01)
                if f >= total { pause(); return }
                if f != shown {
                    shown = f
                    do { try await show(f) } catch is CancellationError { return } catch { problem = error.localizedDescription; pause(); return }
                }
                try? await Task.sleep(for: .milliseconds(3))
            }
        }
    }

    func pause() {
        task?.cancel()
        audio?.pause()
        isPlaying = false
    }

    func seek(_ f: Int) {
        pause()
        frame = f
        task = Task { [weak self] in try? await self?.show(f) }
    }

    nonisolated private static func wave(_ l: [Float], _ r: [Float]) -> Data {
        var d = Data(capacity: 44 + l.count * 4)
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let bytes = UInt32(l.count * 4), rate = UInt32(Sound.rate)
        d.append(contentsOf: Array("RIFF".utf8)); put(bytes + 36)
        d.append(contentsOf: Array("WAVEfmt ".utf8)); put(UInt32(16)); put(UInt16(1)); put(UInt16(2)); put(rate); put(rate * 4); put(UInt16(4)); put(UInt16(16))
        d.append(contentsOf: Array("data".utf8)); put(bytes)
        var s = [Int16](repeating: 0, count: l.count * 2)
        for i in l.indices { s[i * 2] = Int16(max(-1, min(1, l[i])) * 32767); s[i * 2 + 1] = Int16(max(-1, min(1, r[i])) * 32767) }
        s.withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }
}

/// Shows frames directly on a layer, which is lighter than an image view for each one.
private struct FrameView: UIViewRepresentable {
    let image: CGImage?
    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.layer.contentsGravity = .resizeAspect
        v.isUserInteractionEnabled = false
        return v
    }
    func updateUIView(_ v: UIView, context: Context) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        v.layer.contents = image
        CATransaction.commit()
    }
}

struct FilmPlayerView: View {
    @State var player: FilmPlayback
    let start: Int
    @Environment(\.dismiss) private var dismiss

    private var place: String {
        let m = player.reel.plan.moment(at: player.frame)
        return player.reel.film.scenes[m.next.map { m.amount > 0.5 ? $0 : m.part } ?? m.part].name
    }
    private func time(_ f: Int) -> String { String(format: "%.1f", Double(f) / Double(player.reel.film.fps)) }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                FrameView(image: player.image).accessibilityLabel("Film")
                if let p = player.problem { Text(p).padding() } else if !player.isReady { ProgressView("Getting the film ready") }
            }
            .contentShape(Rectangle())
            .onTapGesture { player.toggle() }
            HStack(spacing: 14) {
                IconButton(title: "Close player", symbol: "xmark") { player.pause(); dismiss() }.keyboardShortcut(.escape, modifiers: [])
                IconButton(title: player.isPlaying ? "Pause film" : "Resume film", symbol: player.isPlaying ? "pause.fill" : "play.fill") { player.toggle() }
                    .keyboardShortcut(.space, modifiers: []).disabled(!player.isReady)
                Slider(value: Binding { Double(player.frame) } set: { player.seek(Int($0.rounded())) }, in: 0...Double(max(1, player.reel.plan.total - 1)))
                    .disabled(!player.isReady).accessibilityLabel("Position in film")
                VStack(alignment: .trailing, spacing: 1) {
                    Text(place).font(.footnote.weight(.medium)).lineLimit(1)
                    Text("\(time(player.frame)) of \(time(player.reel.plan.total)) s").font(.caption).monospacedDigit().foregroundStyle(Theme.dim)
                }
                .frame(minWidth: 110, alignment: .trailing)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Theme.bar)
        }
        .background(.black)
        .foregroundStyle(Theme.text)
        .tint(Theme.accent)
        .task { await player.load(from: start) }
        .onDisappear { player.pause() }
    }
}
