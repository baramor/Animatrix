import SwiftUI

@main
struct AnimatrixApp: App {
    init() { TextOutline.loops = { TextLayout.of($0).loops } }

    var body: some Scene {
        WindowGroup { RootView().preferredColorScheme(.dark) }
    }
}

/// The scene being worked on, with the storyboard a tap away.
private struct FilmView: View {
    @Bindable var film: FilmModel
    let close: () -> Void
    var body: some View {
        // Each scene gets a fresh studio, so nothing from the last one lingers.
        StudioView(model: film.studio, film: film, close: close).id(ObjectIdentifier(film.studio))
            .fullScreenCover(isPresented: $film.showsStoryboard) { StoryboardView(film: film).preferredColorScheme(.dark) }
    }
}

struct RootView: View {
    private let store = Self.films
    private static let films = ProjectStore(root: URL.documentsDirectory.appendingPathComponent("Films", isDirectory: true))
    @State private var backup = BackupModel(Self.films)
    @State private var film: FilmModel?
    private var studio: StudioModel? { film?.studio }
    @State private var problem: String?

    var body: some View {
        ZStack {
            if let film {
                FilmView(film: film) { self.film = nil }.transition(.opacity)
            } else {
                GalleryView(store: store, backup: backup) { open($0) }.transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: film == nil)
        .modifier(BackupCover(backup: backup))
        // A backup opened from Files, Mail or AirDrop.
        .onOpenURL { backup.restore($0) }
        .alert("Couldn't Open Film", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {
            Button("OK") {}
        } message: { Text(problem ?? "") }
        #if DEBUG
        .task {
            let flags = ProcessInfo.processInfo.arguments
            if flags.contains("-selftest") { await SelfTest.run(); exit(0) }
            if flags.contains("-panels") {
                var w = Workspace.Saved()
                w.open = [.layers, .brush]
                Settings.save(w, "workspace")
            }
            if flags.contains("-fresh") {
                UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier ?? "")
            }
            if studio == nil, flags.contains("-figure") { openFigure() }
            if studio == nil, flags.contains("-demo") { openDemo() }
            if flags.contains("-voice"), let studio, let url = try? SelfTest.voice() { await studio.importSound(url, name: "Voice", at: 0) }
        }
        #endif
    }

    private func open(_ id: UUID) {
        do { film = try FilmModel(id, store: store) } catch { problem = error.localizedDescription }
    }

    #if DEBUG
    /// Draws a simple painted person to try rigs on.
    private func openFigure() {
        let film = AnimDocument.new(name: "Walker", width: 1920, height: 1080, fps: 24)
        do { try store.save(film, changed: [:], codecTag: LZ4Codec().tag) } catch { problem = error.localizedDescription; return }
        open(film.id)
        guard let m = studio else { return }
        let r = m.renderer, body = RigLibrary.person(in: CGRect(x: 640, y: 120, width: 520, height: 840))
        func color(_ role: String) -> String { role.hasSuffix(".L") ? "2F7F79" : (role.hasSuffix(".R") ? "3A6EA5" : (role == "head" ? "F1C9A5" : "E88A3C")) }
        var pen = Brush.presets[2]
        for b in body.bones where b.role != "head" {
            pen.size = b.role == "spine" || b.role == "hips" ? 110 : 52
            m.color = RGBA(hex: color(b.role ?? ""))!
            m.paint("Limb") { id in
                r.beginStroke()
                r.add(ShapeKind.line.stamps(from: CGPoint(x: b.x, y: b.y), to: CGPoint(x: b.tipX, y: b.tipY), even: false, brush: pen), brush: pen)
                return r.commitStroke(to: id, paint: m.currentPaint)
            }
        }
        pen.size = 150
        m.color = RGBA(hex: "F1C9A5")!
        m.paint("Head") { id in
            r.beginStroke()
            r.add(ShapeKind.line.stamps(from: CGPoint(x: 900, y: 200), to: CGPoint(x: 900, y: 260), even: false, brush: pen), brush: pen)
            return r.commitStroke(to: id, paint: m.currentPaint)
        }
    }

    /// Draws a short bouncing ball with the real tools, for automated screenshots.
    private func openDemo() {
        let film = AnimDocument.new(name: "Bouncing ball", width: 1920, height: 1080, fps: 24)
        do { try store.save(film, changed: [:], codecTag: LZ4Codec().tag) } catch { problem = error.localizedDescription; return }
        open(film.id)
        guard let m = studio else { return }
        let r = m.renderer
        for i in 0..<8 {
            if i > 0 { m.addDrawing() }
            let t = Double(i) / 7, y = 860 - abs(sin(t * .pi * 1.5)) * 600, x = 300 + t * 1300
            m.brushID = Brush.presets[1].id
            m.color = RGBA(r: 0.11, g: 0.12, b: 0.15)
            m.paint("Ball") { id in
                r.beginStroke()
                r.add(ShapeKind.ellipse.stamps(from: CGPoint(x: x - 110, y: y - 110), to: CGPoint(x: x + 110, y: y + 110), even: false, brush: m.brush), brush: m.brush)
                return r.commitStroke(to: id, paint: m.currentPaint)
            }
            m.color = RGBA(hex: "E88A3C")!
            let under = m.fillsUnder
            m.fillsUnder = false
            m.fill(at: CGPoint(x: x, y: y))
            m.fillsUnder = under
        }
        m.addLayer()
        m.go(to: 0)
        for (n, brush) in Brush.presets.prefix(9).enumerated() {
            m.brushID = brush.id
            m.color = Settings.starterSwatches[(n + 2) % 8]
            m.paint("Sample") { id in
                r.beginStroke()
                var b = StrokeBuilder(brush: brush)
                var stamps: [Stamp] = []
                for k in 0...40 {
                    let u = Double(k) / 40
                    stamps += b.add(StrokeSample(position: CGPoint(x: 900 + u * 800, y: 90 + Double(n) * 62 + sin(u * 9) * 14), pressure: 0.15 + 0.85 * sin(u * .pi)))
                }
                r.add(stamps + b.finish(), brush: brush)
                return r.commitStroke(to: id, paint: m.currentPaint)
            }
        }
        m.activate(m.document.layers[0].id)
        m.go(to: ProcessInfo.processInfo.arguments.contains("-brushes") ? 0 : 6)
        if ProcessInfo.processInfo.arguments.contains("-play") { m.loops = true; m.togglePlayback() }
    }
    #endif
}
