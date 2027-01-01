import SwiftUI

/// Shows what the in-betweens will look like, and lets arrows say where things go.
struct InBetweenView: View {
    let model: StudioModel
    @Environment(\.dismiss) private var dismiss
    @State private var count = 3
    @State private var timing = InBetweenView.timings[0].name
    @State private var fits = true
    /// The ones that make sense for separate drawings.
    private static let timings = Array(Ease.presets.prefix(4))

    @State private var guides: [InBetween.Guide] = []
    @State private var pull: InBetween.Guide?
    @State private var pages: Pages?
    @State private var made: Made?
    @State private var frames: [UIImage] = []
    @State private var index = 0
    @State private var isPlaying = true
    @State private var failed = false

    /// The two drawings, and the part of the page they use.
    private struct Pages: @unchecked Sendable {
        let first: Bitmap, second: Bitmap
        let area: (x: Int, y: Int, w: Int, h: Int)
        let ghosts: (UIImage, UIImage)
    }
    private struct Made: @unchecked Sendable { let it: InBetween; let guides: [InBetween.Guide] }
    private struct Look: Equatable { var count: Int, timing: String, ready: Int }
    @State private var version = 0

    private var hold: Int { model.activeExposure?.length ?? 1 }
    private var inHold: Bool { fits && hold > count }
    private var ease: Ease { Ease.presets.first { $0.name == timing }?.ease ?? .linear }

    var body: some View {
        NavigationStack {
            Group {
                if let problem = model.inBetweenProblem {
                    Form { Section { Label(problem, systemImage: "info.circle") } }
                } else {
                    GeometryReader { g in
                        // Settings go beside the picture, or under it when the iPad is upright.
                        let isWide = g.size.width > g.size.height
                        let layout = isWide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                        layout {
                            VStack(spacing: 10) { preview; player }.padding(16)
                            settings.frame(width: isWide ? 340 : nil, height: isWide ? nil : 270)
                        }
                    }
                }
            }
            .navigationTitle("In-Betweens")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Make") {
                        let (n, e, f, g, ready) = (count, ease, inHold, guides, made?.guides == guides ? made?.it : nil)
                        dismiss()
                        model.makeInBetweens(n, ease: e, inHold: f, guides: g, ready: ready)
                    }
                    .disabled(model.inBetweenProblem != nil)
                }
            }
        }
        .onAppear {
            // On a hold, match the pace new drawings are made at.
            if hold > 2 { count = min(12, max(1, hold / max(1, model.newDrawingLength) - 1)) }
        }
        .task(id: guides) { await work() }
        .task(id: Look(count: count, timing: timing, ready: version)) { await draw() }
        .task(id: isPlaying) { await play() }
    }

    // MARK: Preview

    private var preview: some View {
        let area: (x: Int, y: Int, w: Int, h: Int) = pages?.area ?? (x: 0, y: 0, w: model.document.width, h: model.document.height)
        return GeometryReader { g in
            let k = min(g.size.width / CGFloat(area.w), g.size.height / CGFloat(area.h)), size = CGSize(width: CGFloat(area.w) * k, height: CGFloat(area.h) * k)
            ZStack {
                Color.white
                if let pages {
                    ghost(pages.ghosts.0, .red)
                    ghost(pages.ghosts.1, .blue)
                }
                if frames.indices.contains(index) { Image(uiImage: frames[index]).resizable() }
                Canvas { c, _ in
                    for g in guides + [pull].compactMap({ $0 }) { arrow(g, in: c, area, k) }
                }
                if made?.guides != guides && !failed {
                    ProgressView().tint(.gray).padding(10).background(.white.opacity(0.85), in: Circle())
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(6)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let g = InBetween.Guide(from: page(v.startLocation, area, k), to: page(v.location, area, k))
                pull = hypot(v.translation.width, v.translation.height) > 5 ? g : nil
            }.onEnded { v in
                pull = nil
                let from = page(v.startLocation, area, k), to = page(v.location, area, k)
                if hypot(v.translation.width, v.translation.height) > 8 { guides.append(.init(from: from, to: to)); return }
                // A tap on an arrow takes it away.
                guides.removeAll { min(hypot($0.from.x - to.x, $0.from.y - to.y), hypot($0.to.x - to.x, $0.to.y - to.y)) * k < 20 }
            })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement()
            .accessibilityLabel("In-between preview, \(guides.count) arrow\(guides.count == 1 ? "" : "s")")
        }
    }

    private func ghost(_ image: UIImage, _ color: Color) -> some View {
        Image(uiImage: image).resizable().renderingMode(.template).foregroundStyle(color.opacity(0.28))
    }

    private func page(_ p: CGPoint, _ area: (x: Int, y: Int, w: Int, h: Int), _ k: CGFloat) -> InBetween.P {
        (min(max(Double(p.x / k), 0), Double(area.w)) + Double(area.x), min(max(Double(p.y / k), 0), Double(area.h)) + Double(area.y))
    }

    private func arrow(_ g: InBetween.Guide, in c: GraphicsContext, _ area: (x: Int, y: Int, w: Int, h: Int), _ k: CGFloat) {
        let a = CGPoint(x: CGFloat(g.from.x - Double(area.x)) * k, y: CGFloat(g.from.y - Double(area.y)) * k)
        let b = CGPoint(x: CGFloat(g.to.x - Double(area.x)) * k, y: CGFloat(g.to.y - Double(area.y)) * k)
        let turn = atan2(b.y - a.y, b.x - a.x)
        var line = Path()
        line.move(to: a)
        line.addLine(to: b)
        for s in [-0.5, 0.5] {
            line.move(to: b)
            line.addLine(to: CGPoint(x: b.x - 13 * cos(turn + s), y: b.y - 13 * sin(turn + s)))
        }
        let dot = Path(ellipseIn: CGRect(x: a.x - 5, y: a.y - 5, width: 10, height: 10)), style = StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round)
        c.stroke(line, with: .color(.white), style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
        c.stroke(line, with: .color(.purple), style: style)
        c.fill(dot, with: .color(.purple))
    }

    private var player: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Button { isPlaying.toggle() } label: { Image(systemName: isPlaying ? "pause.fill" : "play.fill").frame(width: 36, height: 36) }
                    .accessibilityLabel(isPlaying ? "Pause preview" : "Play preview")
                Slider(value: Binding { Double(index) } set: { isPlaying = false; index = Int($0.rounded()) }, in: 0...Double(max(1, frames.count - 1)), step: 1)
                    .accessibilityLabel("Preview step")
                if !guides.isEmpty { Button("Clear Arrows") { guides = [] } }
            }
            Text(note).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var note: String {
        if failed { return "These drawings are too different to join. Drag an arrow from a part to where it belongs, or add a drawing in between." }
        // Nothing wrong with the result: there just isn't far to go.
        if let t = made?.it.travel, made?.guides == guides, t < Double(max(model.document.width, model.document.height)) / 50 {
            return "These two drawings are almost the same, so the in-betweens will look subtle. They show most between poses that are further apart."
        }
        return "Red is this drawing and blue is the next. If a part doesn't follow, drag from it to where it belongs. Tap an arrow to remove it."
    }

    private var settings: some View {
        Form {
            Section {
                Stepper("In-betweens: \(count)", value: $count, in: 1...12).monospacedDigit()
                Picker("Timing", selection: $timing) { ForEach(Self.timings, id: \.name) { Text($0.name).tag($0.name) } }
                Toggle("Fit inside this drawing's hold", isOn: Binding { inHold } set: { fits = $0 }).disabled(hold <= count)
            } footer: {
                Text(inHold ? "Nothing later in the film moves. This drawing's \(hold) frames are shared out." : "Later drawings on this layer move along by \(count * model.newDrawingLength) frames.")
            }
        }
    }

    // MARK: Working it out

    private func work() async {
        failed = false
        if pages == nil {
            guard let s = model.inBetweenSource() else { return }
            pages = await Task.detached(priority: .userInitiated) { () -> Pages? in
                let a = Bitmap(s.first, width: s.width, height: s.height, codec: s.codec), b = Bitmap(s.second, width: s.width, height: s.height, codec: s.codec)
                guard let area = InBetween.room(a, b), let x = Self.picture(a, area), let y = Self.picture(b, area) else { return nil }
                return Pages(first: a, second: b, area: area, ghosts: (x, y))
            }.value
        } else {
            // More arrows may follow.
            try? await Task.sleep(for: .milliseconds(350))
        }
        guard let pages, !Task.isCancelled else { return }
        let now = guides
        let task = Task.detached(priority: .userInitiated) { InBetween(from: pages.first, to: pages.second, guides: now, wide: true, isCancelled: { Task.isCancelled }).map { Made(it: $0, guides: now) } }
        let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        guard !Task.isCancelled, let result else { return }
        failed = result.it.pairCount == 0
        made = result
        version += 1
    }

    private func draw() async {
        guard let pages, let made, made.it.pairCount > 0 else { return }
        let (n, e) = (count, ease)
        let task = Task.detached(priority: .userInitiated) { () -> [UIImage] in
            var out: [UIImage] = []
            for i in 0...(n + 1) {
                if Task.isCancelled { return [] }
                let m = i == 0 ? pages.first : i > n ? pages.second : made.it.frame(min(max(e.value(Double(i) / Double(n + 1)), 0), 1))
                if let p = Self.picture(m, pages.area) { out.append(p) }
            }
            return out
        }
        let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        guard !Task.isCancelled, !result.isEmpty else { return }
        frames = result
        index = min(index, result.count - 1)
    }

    private func play() async {
        while isPlaying && !Task.isCancelled {
            let each = inHold ? Double(hold) / Double(count + 1) : Double(model.newDrawingLength)
            // Rest on both ends, so they can be told from what's between.
            let pause = index == 0 || index >= frames.count - 1 ? 0.45 : 0
            try? await Task.sleep(for: .seconds(max(0.04, each / Double(max(1, model.document.fps))) + pause))
            if Task.isCancelled { return }
            if frames.count > 1 { index = (index + 1) % frames.count }
        }
    }

    private nonisolated static func picture(_ m: Bitmap, _ area: (x: Int, y: Int, w: Int, h: Int)) -> UIImage? {
        let k = max(1, (max(area.w, area.h) + 899) / 900), s = k > 1 ? InBetween.cut(m, area).shrunk(by: k) : InBetween.cut(m, area)
        return PixelImage.make(Data(s.px), width: s.width, height: s.height).map { UIImage(cgImage: $0) }
    }
}
