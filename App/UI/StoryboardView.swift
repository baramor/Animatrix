import SwiftUI

/// Every scene at a glance: order, timing, notes and how one leads to the next.
struct StoryboardView: View {
    @Bindable var film: FilmModel
    @State private var isPicking = false
    @State private var player: Playing?
    @State private var printed: URL?
    @State private var deleting: SceneEntry?
    @State private var showsMusic = false

    private struct Playing: Identifiable { let id = UUID(); let playback: FilmPlayback; let start: Int }

    private var plan: FilmPlan { FilmPlan(film.film) }
    private var fps: Double { Double(max(1, film.film.fps)) }

    var body: some View {
        VStack(spacing: 0) {
            bar
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 380), spacing: 18, alignment: .top)], spacing: 22) {
                    ForEach(Array(film.film.scenes.enumerated()), id: \.element.id) { i, s in
                        SceneCard(film: film, scene: s, number: i + 1, isLast: i == film.film.scenes.count - 1, play: { play(from: plan.parts[i].start) }, delete: { deleting = s })
                            .draggable(s.id.uuidString)
                            .dropDestination(for: String.self) { items, _ in
                                guard let id = items.first.flatMap({ UUID(uuidString: $0) }) else { return false }
                                withAnimation(.snappy) { film.moveScene(id, onto: s.id) }
                                return true
                            }
                    }
                    Button { withAnimation(.snappy) { film.addScene(opens: false) } } label: {
                        Color.clear.aspectRatio(16 / 9, contentMode: .fit).overlay {
                            VStack(spacing: 8) {
                                Image(systemName: "plus").font(.title2)
                                Text("Add Scene").font(.subheadline.weight(.medium))
                            }
                        }
                        .foregroundStyle(Theme.dim)
                        .background(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.dim.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                }
                .padding(24)
                .background { Color.clear.contentShape(Rectangle()).onTapGesture(perform: hideKeyboard) }
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Theme.backdrop)
        .foregroundStyle(Theme.text)
        .tint(Theme.accent)
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.audio]) { result in
            switch result {
            case .success(let url): Task { await film.setMusic(url) }
            case .failure(let error): film.problem = error.localizedDescription
            }
        }
        .fullScreenCover(item: $player) { FilmPlayerView(player: $0.playback, start: $0.start) }
        .sheet(item: $printed) { url in
            NavigationStack {
                ContentUnavailableView {
                    Label("Storyboard Ready", systemImage: "doc.richtext")
                } description: { Text("A PDF with six scenes to a page, including your notes.") } actions: {
                    ShareLink(item: url) { Text("Share, Print or Save").fontWeight(.semibold) }.buttonStyle(.borderedProminent)
                }
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { printed = nil } } }
            }
            .presentationDetents([.medium])
        }
        .alert("Delete Scene?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } }, presenting: deleting) { s in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { withAnimation(.snappy) { film.deleteScene(s.id) } }
        } message: { Text("“\($0.name)” will leave the film. You can undo this until you close the film.") }
        .alert("Something Went Wrong", isPresented: Binding { film.problem != nil } set: { if !$0 { film.problem = nil } }) {
            Button("OK") {}
        } message: { Text(film.problem ?? "") }
        .onDisappear { film.save() }
    }

    private var bar: some View {
        HStack(spacing: 6) {
            Button("Done") { film.showsStoryboard = false }.fontWeight(.semibold).padding(.horizontal, 10).frame(minHeight: 40).keyboardShortcut(.escape, modifiers: [])
            VStack(alignment: .leading, spacing: 1) {
                Text("Storyboard").font(.subheadline.weight(.semibold))
                Text("\(film.film.scenes.count) scene\(film.film.scenes.count == 1 ? "" : "s"), \(String(format: "%.1f", Double(plan.total) / fps)) s").font(.caption).monospacedDigit().foregroundStyle(Theme.dim)
            }
            .padding(.leading, 6)
            Spacer()
            IconButton(title: "Undo", symbol: "arrow.uturn.backward") { withAnimation(.snappy) { film.undo() } }.keyboardShortcut("z").disabled(!film.canUndo)
            IconButton(title: "Redo", symbol: "arrow.uturn.forward") { withAnimation(.snappy) { film.redo() } }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!film.canRedo)
            Theme.line.frame(width: 1, height: 24).padding(.horizontal, 6)
            IconButton(title: "Film music", symbol: "music.note", isOn: film.film.music != nil) { showsMusic = true }
                .popover(isPresented: $showsMusic) { music.padding(18).frame(width: 300).presentationCompactAdaptation(.popover) }
            IconButton(title: "Storyboard PDF", symbol: "printer") {
                do { printed = try StoryboardPDF.write(film.film) { film.thumbnail($0) } } catch { film.problem = error.localizedDescription }
            }
            Button { play(from: 0) } label: {
                Label("Play Film", systemImage: "play.fill").fontWeight(.semibold).padding(.horizontal, 16).frame(height: 40)
                    .foregroundStyle(Theme.onAccent).background(Theme.accent, in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(PressStyle())
            .padding(.leading, 6)
        }
        .padding(.horizontal, 10)
        .frame(height: 54)
        .background(Theme.bar)
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
    }

    private func play(from start: Int) {
        hideKeyboard()
        guard film.save() else { return }
        do { player = Playing(playback: FilmPlayback(try FilmReel(film.film, store: film.store)), start: start) } catch { film.problem = error.localizedDescription }
    }

    @ViewBuilder private var music: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let m = film.film.music {
                Label(m.name, systemImage: "music.note").font(.subheadline.weight(.semibold)).lineLimit(1)
                LabeledSlider(title: "Volume", value: Binding { film.film.music?.volume ?? 0 } set: { v in film.editMusic { $0?.volume = v } })
                Toggle("Fade out at the end", isOn: Binding { film.film.music?.fadesOut ?? false } set: { v in film.editMusic { $0?.fadesOut = v } }).font(.subheadline)
                HStack {
                    Button("Replace") { choose() }
                    Spacer()
                    Button("Remove", role: .destructive) { film.editMusic { $0 = nil } }
                }
                .font(.subheadline)
            } else {
                Text("Music here plays under the whole film, across every scene.").font(.subheadline).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                Button(film.isLoadingMusic ? "Reading…" : "Choose Music") { choose() }.fontWeight(.semibold).disabled(film.isLoadingMusic)
            }
        }
    }

    private func choose() {
        showsMusic = false
        // The file picker can't open until the popover has gone.
        Task { try? await Task.sleep(for: .milliseconds(450)); isPicking = true }
    }
}

@MainActor private func hideKeyboard() { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }

extension URL: @retroactive Identifiable { public var id: String { absoluteString } }

private struct SceneCard: View {
    let film: FilmModel
    let scene: SceneEntry
    let number: Int
    let isLast: Bool
    let play: () -> Void
    let delete: () -> Void
    @State private var showsLength = false
    @State private var showsChange = false

    fileprivate var fps: Double { Double(max(1, film.film.fps)) }
    private func seconds(_ n: Int) -> String { String(format: "%.1f s", Double(n) / fps) }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Button { if film.open(scene.id) { film.showsStoryboard = false } } label: {
                ZStack {
                    Color.black
                    if let i = film.thumbnail(scene.id) { Image(uiImage: i).resizable().scaledToFit() } else { Color.white.overlay { Text("Empty").foregroundStyle(.gray) } }
                }
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay { if scene.id == film.current { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.accent, lineWidth: 2.5) } }
                .overlay(alignment: .topLeading) {
                    Text("\(number)").font(.footnote.weight(.bold)).monospacedDigit().padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.black.opacity(0.65), in: Capsule()).padding(8)
                }
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Open \(scene.name)")
            HStack(spacing: 4) {
                field("Name", \.name).font(.subheadline.weight(.semibold))
                Menu {
                    Button("Play From Here", systemImage: "play", action: play)
                    Button("Duplicate", systemImage: "plus.square.on.square") { withAnimation(.snappy) { film.duplicateScene(scene.id) } }
                    Button("Add Scene After", systemImage: "plus") { withAnimation(.snappy) { film.addScene(after: scene.id, opens: false) } }
                    Button("Move Earlier", systemImage: "arrow.left") { withAnimation(.snappy) { film.moveScene(scene.id, by: -1) } }.disabled(number == 1)
                    Button("Move Later", systemImage: "arrow.right") { withAnimation(.snappy) { film.moveScene(scene.id, by: 1) } }.disabled(isLast)
                    Button("Delete", systemImage: "trash", role: .destructive, action: delete).disabled(!film.hasManyScenes)
                } label: { Image(systemName: "ellipsis").frame(width: 36, height: 34).contentShape(Rectangle()) }
                .accessibilityLabel("\(scene.name) options")
            }
            box("Action", \.action)
            box("Dialogue", \.dialogue)
            box("Notes", \.notes)
            HStack(spacing: 8) {
                chip(seconds(scene.playedFrames), scene.length == nil ? "clock" : "clock.badge.checkmark", "Length of \(scene.name)") { showsLength = true }
                    .popover(isPresented: $showsLength) { length.padding(18).frame(width: 290).presentationCompactAdaptation(.popover) }
                chip(changeTitle, "arrow.right", "After \(scene.name)") { showsChange = true }
                    .popover(isPresented: $showsChange) { change.padding(18).frame(width: 290).presentationCompactAdaptation(.popover) }
            }
        }
        .padding(12)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 16))
    }

    fileprivate var usable: SceneChange? { scene.change.flatMap { isLast && $0.kind.overlaps ? nil : $0 } }
    private var changeTitle: String { usable?.kind.title ?? (isLast ? "End" : "Cut") }

    private func field(_ title: String, _ path: WritableKeyPath<SceneEntry, String>) -> some View {
        TextField(title, text: Binding { scene[keyPath: path] } set: { v in film.editScene(scene.id, title) { $0[keyPath: path] = v } }, axis: .vertical)
            .accessibilityLabel("\(title) of scene \(number)")
    }
    private func box(_ title: String, _ path: WritableKeyPath<SceneEntry, String>) -> some View {
        field(title, path).font(.footnote).lineLimit(1...5)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(Theme.backdrop.opacity(0.7), in: RoundedRectangle(cornerRadius: 8))
    }
    private func chip(_ title: String, _ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button { hideKeyboard(); action() } label: {
            Label(title, systemImage: symbol).font(.footnote.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8).monospacedDigit()
                .frame(maxWidth: .infinity, minHeight: 36).background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(label)
        .accessibilityValue(title)
    }

    @ViewBuilder private var length: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Set the length", isOn: Binding { scene.length != nil } set: { on in film.editScene(scene.id, "Set") { $0.length = on ? max($0.frames, Int(fps * 2)) : nil } })
            if let n = scene.length {
                LabeledSlider(title: "Length", value: Binding { Double(n) / fps } set: { v in film.editScene(scene.id, "Length") { $0.length = max(1, Int((v * fps).rounded())) } },
                              range: 0.1...30, curved: true, format: { String(format: "%.1f s", $0) })
            }
            Text(scene.length == nil ? "Lasts as long as what you've drawn, \(seconds(scene.frames))." : "The last drawing holds if there isn't enough, so one sketch is enough to time a scene.")
                .font(.footnote).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var change: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 0) {
                option(isLast ? "Just End" : "Cut", nil)
                ForEach(SceneChange.Kind.allCases.filter { !isLast || !$0.overlaps }) { k in
                    option(isLast ? (k == .fadeBlack ? "Fade to Black" : "Fade to White") : k.title, k)
                }
            }
            if let c = usable {
                LabeledSlider(title: "Time", value: Binding { Double(c.frames) / fps } set: { v in film.editScene(scene.id, "Change time") { $0.change?.frames = max(2, Int((v * fps).rounded())) } },
                              range: 0.1...4, format: { String(format: "%.1f s", $0) })
                if c.kind.overlaps { Text("Both scenes play during the change, so the film gets a little shorter.").font(.footnote).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true) }
            }
        }
    }
}

extension SceneCard {
    fileprivate func option(_ title: String, _ kind: SceneChange.Kind?) -> some View {
        let isOn = usable?.kind == kind
        return Button {
            film.editScene(scene.id, "Change") { s in s.change = kind.map { SceneChange(kind: $0, frames: s.change?.frames ?? Int(fps * 0.75)) } }
        } label: {
            HStack {
                Text(title)
                Spacer()
                if isOn { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Theme.accent) }
            }
            .font(.subheadline).frame(minHeight: 38).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Jumps between scenes without leaving the studio.
struct SceneMenu: View {
    let film: FilmModel
    var body: some View {
        Menu {
            ForEach(film.film.scenes) { s in
                Button { film.open(s.id) } label: { if s.id == film.current { Label(s.name, systemImage: "checkmark") } else { Text(s.name) } }
            }
            Divider()
            Button("Add Scene After This", systemImage: "plus") { film.addScene(after: film.current, opens: true) }
        } label: {
            HStack(spacing: 5) {
                Text(film.film.scenes[film.currentIndex].name).lineLimit(1).frame(maxWidth: 90)
                Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }
            .font(.footnote.weight(.medium)).foregroundStyle(Theme.text)
            .padding(.horizontal, 10).frame(height: 34).background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
        }
        .fixedSize()
        .accessibilityLabel("Scene")
    }
}
