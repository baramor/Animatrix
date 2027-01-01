import SwiftUI
import UIKit

func trace(_ text: @autoclosure () -> String) {
    #if DEBUG
    let line = Data((String(format: "%.2f ", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000)) + text() + "\n").utf8), url = URL(fileURLWithPath: "/tmp/animatrix-trace.txt")
    if let f = try? FileHandle(forWritingTo: url) { f.seekToEndOfFile(); f.write(line); try? f.close() } else { try? line.write(to: url) }
    #endif
}

/// Hold to pick something up on the timeline. Drag to move it, or let go without moving for its menu.
struct HoldToMove: ViewModifier {
    let model: StudioModel
    let cell: Double
    var isLocked = false
    /// Distance dragged so far, in points.
    @Binding var shift: Double
    @Binding var isLifted: Bool
    /// Called with whole frames moved.
    let move: (Int) -> Void
    let menu: () -> Void
    @GestureState private var isHeld = false

    func body(content: Content) -> some View {
        content
            .gesture(LongPressGesture(minimumDuration: 0.3).sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
                .updating($isHeld) { value, held, _ in if case .second(true, _) = value { held = true } }
                .onChanged { value in
                    guard case .second(true, let drag) = value, !isLocked else { return }
                    shift = drag.map { Double($0.translation.width) } ?? 0
                })
            // Watching the hold itself also catches a finger lifted without moving.
            .onChange(of: isHeld) { _, held in
                if held {
                    model.stop()
                    model.isTimelineBusy = true
                    isLifted = true
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                } else {
                    let frames = Int((shift / cell).rounded()), didDrag = abs(shift) > 8
                    model.isTimelineBusy = false
                    isLifted = false
                    shift = 0
                    if frames != 0 { move(frames) } else if !didDrag { menu() }
                }
            }
    }
}

/// Hold a drawing to carry it along the timeline, with every other picked one. Letting go without moving asks for its menu.
struct HoldToCarry: ViewModifier {
    let model: StudioModel
    let hold: Double
    /// The drawings that come along, or nil if they can't move.
    let carried: () -> Set<UUID>?
    let menu: () -> Void
    @GestureState private var isHeld = false
    @State private var hasMoved = false

    func body(content: Content) -> some View {
        content
            .gesture(LongPressGesture(minimumDuration: hold).sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
                .updating($isHeld) { value, held, _ in if case .second(true, _) = value { held = true } }
                .onChanged { value in
                    guard case .second(true, let drag?) = value else { return }
                    trace("hold drag \(drag.translation.width)")
                    if abs(drag.translation.width) > 8 { hasMoved = true }
                    model.timelineTouch?.carry(from: drag.startLocation.x, to: drag.location.x)
                })
            // Watching the hold itself also catches a finger lifted without moving.
            .onChange(of: isHeld) { _, held in
                trace("held \(held) moved \(hasMoved)")
                if held {
                    model.stop()
                    model.isTimelineBusy = true
                    hasMoved = false
                    if let ids = carried() { model.beginCarry(ids) }
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                } else {
                    model.isTimelineBusy = false
                    model.timelineTouch?.endCarry()
                    model.endCarry()
                    if !hasMoved && !model.picksDrawings { menu() }
                }
            }
    }
}

/// An edge to drag. It takes hold the moment it's touched, so waiting on it never picks up what it belongs to,
/// and it reaches past the edge, so even a drawing one frame wide has something to grab.
struct EdgeHandle: View {
    let model: StudioModel
    /// How far it reaches into the block and out of it.
    let inside: CGFloat
    let outside: CGFloat
    var isStart = false
    let label: String
    /// Resting a moment, before or during the drag, leaves everything else where it is.
    var canPin = false
    /// Points dragged so far, or nil when let go without a result, and whether the rest stays put.
    let drag: (Double?, Bool) -> Void
    let done: (Double, Bool) -> Void
    var menu: () -> Void = {}
    @GestureState private var isHeld = false
    @State private var began: Date?
    @State private var isPinned = false
    @State private var rest: CGFloat?
    @State private var restAt = Date.distantPast
    @State private var far = 0.0
    @State private var timer: Task<Void, Never>?
    static let pinTime = 0.4

    var body: some View {
        // The mark stands on the edge itself.
        ZStack(alignment: isStart ? .trailing : .leading) {
            Color.clear
            Capsule().fill(isPinned ? Color.white : Theme.accent).overlay(Capsule().strokeBorder(.black.opacity(0.35), lineWidth: 1))
                .frame(width: isHeld ? 9 : 7, height: isHeld ? 30 : 24)
                .overlay {
                    if isPinned {
                        Image(systemName: "pin.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.onAccent)
                            .frame(width: 22, height: 22).background(Color.white, in: Circle()).fixedSize()
                    }
                }
                .padding(isStart ? .trailing : .leading, max(0, inside - 3.5))
        }
        .frame(width: inside + outside, height: TimelineTracks.row)
        .contentShape(Rectangle())
        .offset(x: isStart ? -outside : outside)
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($isHeld) { _, held, _ in held = true }
            .onChanged {
                if began == nil { began = Date(); model.stop() }
                model.isTimelineBusy = true
                far = Double($0.translation.width)
                if canPin { watch($0.translation.width, $0.time) }
                drag(far, isPinned)
            }
            .onEnded { v in
                let isLong = Date().timeIntervalSince(began ?? Date()) > 0.5, by = Double(v.translation.width)
                timer?.cancel()
                done(by, isPinned)
                // Holding without dragging asks for the menu, as it does anywhere else on the block.
                if isLong, abs(by) < 4, abs(v.translation.height) < 8 { menu() }
            })
        .onChange(of: isHeld) { _, held in
            // Also reached when the system takes the touch away.
            if !held {
                model.isTimelineBusy = false
                began = nil
                timer?.cancel()
                (rest, isPinned) = (nil, false)
                drag(nil, false)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(label)
    }

    /// Starts the wait again whenever the finger moves on.
    private func watch(_ x: CGFloat, _ time: Date) {
        if let rest, abs(rest - x) < 5 { return }
        // A busy iPad can hear late that the finger had already moved on, so its own clock decides.
        if isPinned {
            guard time.timeIntervalSince(restAt) < Self.pinTime else { return }
            isPinned = false
        }
        rest = x
        restAt = time
        timer?.cancel()
        timer = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.pinTime))
            guard !Task.isCancelled else { return }
            isPinned = true
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
            drag(far, true)
        }
    }
}

/// Lets one finger scrub by swiping sideways anywhere on the tracks. Two fingers scroll
/// the timeline, and one finger still scrolls up and down. While drawings are being picked, the same
/// swipe picks what it passes over, or moves the picked ones when it starts on one of them.
struct TimelineScrubber: UIViewRepresentable {
    let model: StudioModel
    let cell: Double
    let lanes: [TimelineTracks.Lane]

    func makeUIView(context: Context) -> ScrubView { ScrubView(model: model) }
    func updateUIView(_ view: ScrubView, context: Context) {
        view.cell = cell
        view.lanes = lanes
    }
    static func dismantleUIView(_ view: ScrubView, coordinator: ()) { view.detach() }

    final class ScrubView: UIView, UIGestureRecognizerDelegate {
        private let model: StudioModel
        var cell = 22.0
        var lanes: [TimelineTracks.Lane] = []
        private enum Use { case scrub, pick(from: CGPoint, before: Set<UUID>), carry(from: CGFloat) }
        private var use = Use.scrub
        /// The finger of a drawing held by `HoldToCarry`, across the screen, and where on the timeline it set off.
        private var held: (x: CGFloat, from: CGFloat)?
        /// A drawing hears every touch first, for taps and holds. That mustn't rule out a swipe that starts on it;
        /// once something is really held, `isTimelineBusy` does.
        private final class Swipe: UIPanGestureRecognizer {
            override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
        }
        private let pan = Swipe()
        private weak var scroll: UIScrollView?
        private var link: CADisplayLink?

        init(model: StudioModel) {
            self.model = model
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            pan.addTarget(self, action: #selector(panned))
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("Created in code only") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, scroll == nil else { return }
            var v = superview
            while let u = v, !(u is UIScrollView) { v = u.superview }
            guard let s = v as? UIScrollView else { return }
            scroll = s
            model.timelineTouch = self
            s.addGestureRecognizer(pan)
            s.panGestureRecognizer.require(toFail: pan)
        }

        func detach() {
            link?.invalidate()
            link = nil
            pan.view?.removeGestureRecognizer(pan)
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            trace("touch on \(type(of: touch.view)) at \(touch.location(in: scroll)) others \(touch.gestureRecognizers?.map { "\(type(of: $0)) \($0.state.rawValue)" } ?? [])")
            return true
        }
        override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            trace("begin? \(g === pan) busy \(model.isTimelineBusy) at \(pan.location(in: scroll)) v \(pan.velocity(in: scroll))")
            guard g === pan, let scroll, !model.isTimelineBusy else { return false }
            let p = pan.location(in: scroll), v = pan.velocity(in: scroll)
            guard p.x - scroll.contentOffset.x > TimelineTracks.names else { return false }
            // The ruler is only for scrubbing, so any direction will do there.
            return p.y - scroll.contentOffset.y < TimelineTracks.ruler || abs(v.x) > abs(v.y)
        }

        @objc private func panned() {
            defer { trace("pan \(pan.state.rawValue) use \(use) lanes \(lanes.count) picked \(model.pickedCount) by \(model.carriedBy)") }
            switch pan.state {
            case .began:
                model.stop()
                use = .scrub
                if let scroll, model.picksDrawings {
                    // Where the finger came down, not where the swipe was noticed.
                    let p = pan.location(in: scroll), t = pan.translation(in: scroll), from = CGPoint(x: p.x - t.x, y: p.y - t.y)
                    if from.y - scroll.contentOffset.y >= TimelineTracks.ruler {
                        if let id = drawings(in: CGRect(origin: from, size: .zero)).first, model.pickedDrawings.contains(id) {
                            use = .carry(from: from.x)
                            model.beginCarry(model.pickedDrawings)
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        } else { use = .pick(from: from, before: model.pickedDrawings) }
                    }
                }
                if case .scrub = use { model.isScrubbing = true }
                startLink()
                follow()
            case .changed: follow()
            default:
                switch use {
                case .scrub: model.isScrubbing = false
                case .pick: model.marquee = nil
                case .carry: if pan.state == .ended { model.endCarry() } else { model.cancelCarry() }
                }
                stopLink()
            }
        }

        private func startLink() {
            guard link == nil else { return }
            let l = CADisplayLink(target: LinkTarget(self), selector: #selector(LinkTarget.tick))
            l.add(to: .main, forMode: .common)
            link = l
        }
        private func stopLink() {
            link?.invalidate()
            link = nil
        }

        /// Drawings that can be picked and touch this box, in timeline points.
        private func drawings(in box: CGRect) -> Set<UUID> {
            let x = (box.minX - TimelineTracks.names) / cell, end = (box.maxX - TimelineTracks.names) / cell
            var out = Set<UUID>()
            for lane in lanes where lane.bottom > box.minY && lane.top <= box.maxY {
                for id in lane.layers {
                    guard let i = model.document.index(of: id), model.document.canPick(model.document.layers[i]) else { continue }
                    for e in model.document.layers[i].exposures where CGFloat(e.end) > x && CGFloat(e.start) <= end { out.insert(e.id) }
                }
            }
            return out
        }

        // MARK: Carrying a held drawing

        private func timelineX(_ x: CGFloat) -> CGFloat { scroll?.convert(CGPoint(x: x, y: 0), from: nil).x ?? x }

        func carry(from: CGFloat, to: CGFloat) {
            guard model.carryOrigin != nil else { return }
            held = (to, held?.from ?? timelineX(from))
            startLink()
            followHeld()
        }
        func endCarry() {
            guard held != nil else { return }
            held = nil
            stopLink()
        }
        private func followHeld() { if let held { model.carry(by: Double(timelineX(held.x) - held.from), cell: cell) } }

        private func follow() {
            guard let scroll else { return }
            let p = pan.location(in: scroll)
            switch use {
            case .carry(let from):
                model.carry(by: Double(p.x - from), cell: cell)
                return
            case .pick(let from, let before):
                let box = CGRect(x: min(from.x, p.x), y: min(from.y, p.y), width: abs(p.x - from.x), height: abs(p.y - from.y))
                model.marquee = box
                let found = before.union(drawings(in: box))
                if found != model.pickedDrawings {
                    model.pickedDrawings = found
                    UISelectionFeedbackGenerator().selectionChanged()
                }
                return
            case .scrub: break
            }
            model.scrub(to: max(0, Int((Double(pan.location(in: scroll).x - TimelineTracks.names) / cell).rounded(.down))))
        }

        /// Holding near either end keeps the film moving past.
        fileprivate func pullAtEdges() {
            guard let scroll else { return }
            let x = (held.map { timelineX($0.x) } ?? pan.location(in: scroll).x) - scroll.contentOffset.x
            let left = TimelineTracks.names + 36, right = scroll.bounds.width - 44
            let push = x > right ? (x - right) / 44 : (x < left ? (x - left) / 36 : 0)
            guard push != 0 else { return }
            let most = max(0, scroll.contentSize.width - scroll.bounds.width)
            let to = min(max(scroll.contentOffset.x + max(-1, min(1, push)) * 9, 0), most)
            guard to != scroll.contentOffset.x else { return }
            scroll.contentOffset.x = to
            if held != nil { followHeld() } else { follow() }
        }

        /// A display link keeps its target alive, so it gets this stand-in.
        private final class LinkTarget: NSObject {
            weak var owner: ScrubView?
            init(_ owner: ScrubView) { self.owner = owner }
            @MainActor @objc func tick() { owner?.pullAtEdges() }
        }
    }
}
