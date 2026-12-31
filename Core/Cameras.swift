import Foundation

/// A second, third or later camera. The first is `AnimDocument.camera`, which has no id.
struct ExtraCamera: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var camera: Camera
}

/// The moment the film switches to another camera.
struct CameraCut: Codable, Hashable, Identifiable {
    var id = UUID()
    var frame: Int
    /// Nil is the first camera.
    var camera: UUID?
    /// Frames spent gliding over from the camera before. 0 switches at once.
    var glide = 0
}

extension AnimDocument {
    /// Every camera, first one first.
    var cameras: [(id: UUID?, name: String, camera: Camera)] {
        guard let camera else { return [] }
        return [(nil, moreCameras?.isEmpty ?? true ? "Camera" : "Camera 1", camera)] + (moreCameras ?? []).map { ($0.id, $0.name, $0.camera) }
    }
    func camera(_ id: UUID?) -> Camera? { id == nil ? camera : moreCameras?.first { $0.id == id }?.camera }
    mutating func editCamera(_ id: UUID?, _ change: (inout Camera) -> Void) {
        if id == nil { if camera != nil { change(&camera!) } } else if let i = moreCameras?.firstIndex(where: { $0.id == id }) { change(&moreCameras![i].camera) }
    }

    /// Cuts in order, ignoring any to cameras that are gone or that change nothing.
    var usedCuts: [CameraCut] {
        guard camera != nil, !(moreCameras ?? []).isEmpty else { return [] }
        var out: [CameraCut] = [], now: UUID?
        for c in (cameraCuts ?? []).sorted(by: { $0.frame < $1.frame }) where c.camera != now && camera(c.camera) != nil { out.append(c); now = c.camera }
        return out
    }
    /// The camera the film sees through at a frame.
    func liveCamera(at frame: Int) -> UUID? { usedCuts.last { $0.frame <= frame }?.camera }

    /// Stretches of the film each camera covers, up to the end.
    func cameraSpans(_ id: UUID?) -> [FrameRange] {
        let cuts = usedCuts, end = frameCount
        var out: [FrameRange] = []
        var now: UUID?, from = 0
        for c in cuts + [CameraCut(frame: end, camera: nil)] {
            if now == id, min(c.frame, end) > from { out.append(FrameRange(first: from, last: min(c.frame, end) - 1)) }
            now = c.camera
            from = c.frame
        }
        return out
    }

    /// Switches cameras at a frame, or takes back a switch that is no longer one.
    mutating func cut(to id: UUID?, at frame: Int, glide: Int = 0) {
        var list = (cameraCuts ?? []).filter { $0.frame != frame }
        list.append(CameraCut(frame: frame, camera: id, glide: glide))
        cameraCuts = list
        cameraCuts = usedCuts.isEmpty ? nil : usedCuts
    }

    mutating func removeCamera(_ id: UUID?) {
        if let id {
            moreCameras?.removeAll { $0.id == id }
            cameraCuts?.removeAll { $0.camera == id }
        } else if let next = moreCameras?.first {
            // The next camera takes the first one's place.
            camera = next.camera
            moreCameras!.removeFirst()
            cameraCuts = cameraCuts?.compactMap { var c = $0; if c.camera == nil { return nil }; if c.camera == next.id { c.camera = nil }; return c }
        } else { camera = nil }
        if moreCameras?.isEmpty ?? true { moreCameras = nil }
        if usedCuts.isEmpty { cameraCuts = nil }
    }

    /// Where the film's view is at a frame, part-way between two cameras during a glide.
    /// `held` keeps using the cameras of another frame, to measure movement across a cut.
    func viewPose(at frame: Double, held: Int? = nil) -> Pose? {
        guard let first = camera else { return nil }
        let cuts = usedCuts, whole = held ?? Int(frame.rounded(.down))
        guard let i = cuts.lastIndex(where: { $0.frame <= whole }) else { return first.pose(at: frame, fps: fps) }
        let cut = cuts[i], b = (camera(cut.camera) ?? first).pose(at: frame, fps: fps)
        // A glide never outlasts the time before the next cut.
        let glide = i + 1 < cuts.count ? min(cut.glide, cuts[i + 1].frame - cut.frame) : cut.glide
        guard glide > 0, frame < Double(cut.frame + glide) else { return b }
        let a = (camera(i > 0 ? cuts[i - 1].camera : nil) ?? first).pose(at: frame, fps: fps)
        let t = Ease.easeInOut.value(min(max((frame - Double(cut.frame) + 1) / Double(glide + 1), 0), 1))
        var p = b
        p.x = a.x + (b.x - a.x) * t
        p.y = a.y + (b.y - a.y) * t
        p.rotation = a.rotation + (b.rotation - a.rotation) * t
        // Zooming feels even when it multiplies.
        p.scaleX = max(0.01, a.scaleX) * pow(max(0.01, b.scaleX) / max(0.01, a.scaleX), t)
        p.scaleY = p.scaleX
        return p
    }

    /// Maps the finished picture's pixels to canvas pixels, or nil with no camera.
    func viewMatrix(at frame: Double, held: Int? = nil) -> Affine? {
        guard let camera, let p = viewPose(at: frame, held: held) else { return nil }
        return camera.matrix(for: p, canvasWidth: Double(width), canvasHeight: Double(height))
    }
}
