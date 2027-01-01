import SwiftUI
import UIKit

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
/// the timeline, and one finger still scrolls up and down.
struct TimelineScrubber: UIViewRepresentable {
    let model: StudioModel
    let cell: Double

    func makeUIView(context: Context) -> ScrubView { ScrubView(model: model) }
    func updateUIView(_ view: ScrubView, context: Context) { view.cell = cell }
    static func dismantleUIView(_ view: ScrubView, coordinator: ()) { view.detach() }

    final class ScrubView: UIView, UIGestureRecognizerDelegate {
        private let model: StudioModel
        var cell = 22.0
        private let pan = UIPanGestureRecognizer()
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
            s.addGestureRecognizer(pan)
            s.panGestureRecognizer.require(toFail: pan)
        }

        func detach() {
            link?.invalidate()
            link = nil
            pan.view?.removeGestureRecognizer(pan)
        }

        override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard g === pan, let scroll, !model.isTimelineBusy else { return false }
            let p = pan.location(in: scroll), v = pan.velocity(in: scroll)
            guard p.x - scroll.contentOffset.x > TimelineTracks.names else { return false }
            // The ruler is only for scrubbing, so any direction will do there.
            return p.y - scroll.contentOffset.y < TimelineTracks.ruler || abs(v.x) > abs(v.y)
        }

        @objc private func panned() {
            switch pan.state {
            case .began:
                model.stop()
                model.isScrubbing = true
                let l = CADisplayLink(target: LinkTarget(self), selector: #selector(LinkTarget.tick))
                l.add(to: .main, forMode: .common)
                link = l
                follow()
            case .changed: follow()
            default:
                model.isScrubbing = false
                link?.invalidate()
                link = nil
            }
        }

        private func follow() {
            guard let scroll else { return }
            model.scrub(to: max(0, Int((Double(pan.location(in: scroll).x - TimelineTracks.names) / cell).rounded(.down))))
        }

        /// Holding near either end keeps the film moving past.
        fileprivate func pullAtEdges() {
            guard let scroll, model.isScrubbing else { return }
            let x = pan.location(in: scroll).x - scroll.contentOffset.x
            let left = TimelineTracks.names + 36, right = scroll.bounds.width - 44
            let push = x > right ? (x - right) / 44 : (x < left ? (x - left) / 36 : 0)
            guard push != 0 else { return }
            let most = max(0, scroll.contentSize.width - scroll.bounds.width)
            let to = min(max(scroll.contentOffset.x + max(-1, min(1, push)) * 9, 0), most)
            guard to != scroll.contentOffset.x else { return }
            scroll.contentOffset.x = to
            follow()
        }

        /// A display link keeps its target alive, so it gets this stand-in.
        private final class LinkTarget: NSObject {
            weak var owner: ScrubView?
            init(_ owner: ScrubView) { self.owner = owner }
            @MainActor @objc func tick() { owner?.pullAtEdges() }
        }
    }
}
