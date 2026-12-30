import SwiftUI
import UIKit

/// Building, posing and weighting bones on the canvas.
extension CanvasUIView {
    enum RigAction {
        case none
        case newBone(from: CGPoint, to: CGPoint, parent: UUID?)
        case joint(UUID, tip: Bool)
        case turn(UUID, last: CGPoint)
        case reach(UUID)
        case carry(UUID, last: CGPoint)
        case weigh(last: CGPoint)
    }

    /// What the weight picture was made from, so it is only remade when needed.
    struct HeatKey: Equatable { var version: Int; var bone: UUID }

    func setUpRigLayers() {
        heat.magnificationFilter = .linear
        heat.anchorPoint = .zero
        boneFill.fillColor = UIColor(white: 1, alpha: 0.6).cgColor
        boneFill.strokeColor = UIColor(white: 0.12, alpha: 0.9).cgColor
        bonePicked.fillColor = UIColor(Theme.accent).withAlphaComponent(0.75).cgColor
        bonePicked.strokeColor = UIColor(white: 0.12, alpha: 0.9).cgColor
        bonePins.fillColor = UIColor(Theme.playhead).cgColor
        bonePins.strokeColor = UIColor.white.cgColor
        for l in [boneFill, bonePicked, bonePins] { l.lineWidth = 1.5 }
        for l in [heat, boneFill, bonePicked, bonePins] { layer.addSublayer(l) }
    }

    private func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y, l = dx * dx + dy * dy
        let t = l > 0 ? min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / l, 0), 1) : 0
        return hypot(p.x - a.x - dx * t, p.y - a.y - dy * t)
    }

    /// Joint and tip of every bone as shown, in view points.
    private func placed(_ rig: Rig) -> [(bone: Bone, joint: CGPoint, tip: CGPoint)] {
        let t = rig.transforms(model.tool == .pose ? rig.pose(at: Double(model.currentFrame)) : RigPose()), m = art
        return rig.bones.map { b in
            let j = rig.joint(b.id, t), e = rig.tip(b.id, t)
            return (b, CGPoint(x: j.x, y: j.y).applying(m), CGPoint(x: e.x, y: e.y).applying(m))
        }
    }

    /// Returns true if it dealt with the touch.
    func beginRig(at p: CGPoint, _ c: CGPoint) -> Bool {
        guard model.tool.needsRig, let rig = model.activeRig else { return false }
        if model.looksThroughCamera { model.show("Leave the camera view to work on bones."); return true }
        guard model.canPaint() else { return true }
        vectorStart = p
        vectorMoved = false
        let all = placed(rig)
        func near(_ q: CGPoint, _ limit: CGFloat = 22) -> Bool { hypot(q.x - p.x, q.y - p.y) < limit }
        // The picked bone wins where joints overlap.
        let order = all.sorted { a, b in a.bone.id == model.selectedBone && b.bone.id != model.selectedBone }
        let body = order.min { distance(p, $0.joint, $0.tip) < distance(p, $1.joint, $1.tip) }.flatMap { distance(p, $0.joint, $0.tip) < 16 ? $0.bone.id : nil }

        switch model.tool {
        case .bones where model.addsBones:
            if let end = order.first(where: { near($0.tip) }) {
                rigAction = .newBone(from: CGPoint(x: end.bone.tipX, y: end.bone.tipY), to: c, parent: end.bone.id)
            } else if let body {
                model.selectedBone = body
                rigAction = .newBone(from: c, to: c, parent: body)
            } else {
                rigAction = .newBone(from: c, to: c, parent: model.selectedBone ?? rig.bones.first?.id)
            }
        case .bones:
            if let b = order.first(where: { near($0.tip) }) {
                model.selectedBone = b.bone.id
                rigAction = .joint(b.bone.id, tip: true)
            } else if let b = order.first(where: { near($0.joint) }) {
                model.selectedBone = b.bone.id
                rigAction = .joint(b.bone.id, tip: false)
            } else { model.selectedBone = body }
        case .pose:
            // Roots first: the joint that carries the whole body.
            if let b = all.first(where: { $0.bone.parent == nil && near($0.joint) }) {
                model.selectedBone = b.bone.id
                rigAction = .carry(b.bone.id, last: c)
            } else if model.bendsLimbs, let b = order.first(where: { near($0.tip) }) {
                model.selectedBone = b.bone.id
                rigAction = .reach(b.bone.id)
            } else if let id = body ?? order.first(where: { near($0.tip) })?.bone.id {
                model.selectedBone = id
                rigAction = .turn(id, last: c)
            } else { model.selectedBone = nil }
        case .weights:
            guard model.selectedBone != nil else {
                if let body { model.selectedBone = body } else { model.show("Tap a bone first, then paint the area it should move.") }
                return true
            }
            rigAction = .weigh(last: c)
            weigh([c])
        default: break
        }
        return true
    }

    private func weigh(_ points: [CGPoint]) {
        guard let bone = model.selectedBone, let i = model.activeLayerIndex else { return }
        let r = model.weightRadius, s = model.paintsWeightAway ? -0.5 : 0.5
        model.editLive { doc in
            doc.layers[i].weights = (doc.layers[i].weights ?? []) + points.map { WeightDab(bone: bone, x: Double($0.x), y: Double($0.y), radius: r, strength: s) }
        }
    }

    /// Returns true if a rig action is under way.
    func moveRig(_ touches: [UITouch]) -> Bool {
        if case .none = rigAction { return model.tool.needsRig }
        guard let last = touches.last else { return true }
        let p = last.preciseLocation(in: self), c = canvasPoint(p)
        if hypot(p.x - vectorStart.x, p.y - vectorStart.y) > 4 { vectorMoved = true }
        guard vectorMoved else { return true }
        switch rigAction {
        case .none: break
        case .newBone(let from, _, let parent):
            rigAction = .newBone(from: from, to: c, parent: parent)
            model.viewDirty = true
        case .joint(let id, let tip):
            model.editRig("Move Joint", live: true) { $0.moveJoint(of: id, tip: tip, x: Double(c.x), y: Double(c.y)) }
        case .carry(let id, let from):
            rigAction = .carry(id, last: c)
            model.setRigPose { rig, pose in rig.keepingPins(pose) { $0[id].x += Double(c.x - from.x); $0[id].y += Double(c.y - from.y) } }
        case .reach(let id):
            model.setRigPose { rig, pose in rig.keepingPins(pose, except: id) { $0 = rig.reach(id, x: Double(c.x), y: Double(c.y), from: $0) } }
        case .turn(let id, let from):
            rigAction = .turn(id, last: c)
            model.setRigPose { rig, pose in
                let j = rig.joint(id, rig.transforms(pose))
                let d = atan2(Double(c.y) - j.y, Double(c.x) - j.x) - atan2(Double(from.y) - j.y, Double(from.x) - j.x)
                let limit = rig.bone(id)
                return rig.keepingPins(pose, except: id) { $0[id].rotation = limit?.limit($0[id].rotation + atan2(sin(d), cos(d)) * 180 / .pi) ?? 0 }
            }
        case .weigh(let from):
            let gap = CGFloat(model.weightRadius * 0.4), d = hypot(c.x - from.x, c.y - from.y)
            guard d >= gap else { break }
            let n = min(40, Int(d / gap))
            weigh((1...n).map { let t = CGFloat($0) / CGFloat(n); return CGPoint(x: from.x + (c.x - from.x) * t, y: from.y + (c.y - from.y) * t) })
            rigAction = .weigh(last: c)
        }
        return true
    }

    func endRig() {
        if case .none = rigAction { return }
        let done = rigAction
        rigAction = .none
        defer { vectorMoved = false }
        switch done {
        case .none: break
        case .newBone(let from, let to, let parent):
            if vectorMoved, hypot(to.x - from.x, to.y - from.y) * art.meanScale > 12 { model.addBone(from: from, to: to, parent: parent) }
        case .joint: model.endLiveEdit("Move Joint")
        case .carry, .reach, .turn: model.endLiveEdit("Pose")
        case .weigh: model.endLiveEdit("Paint Weights")
        }
        model.viewDirty = true
    }

    func cancelRig() {
        if case .none = rigAction { return }
        if case .newBone = rigAction {} else { model.cancelLiveEdit() }
        rigAction = .none
        vectorMoved = false
        model.viewDirty = true
    }

    /// Bones, pins and the weight picture. Returns false if there are none to show.
    func updateRigMarks() -> Bool {
        for l in [boneFill, bonePicked, bonePins] { l.path = nil }
        heat.isHidden = true
        guard model.tool.needsRig, !model.isPlaying, !model.looksThroughCamera, let rig = model.activeRig else { return false }
        let plain = CGMutablePath(), picked = CGMutablePath(), pins = CGMutablePath()
        func draw(_ a: CGPoint, _ b: CGPoint, _ path: CGMutablePath) {
            let d = max(1, hypot(b.x - a.x, b.y - a.y)), w = min(9, d * 0.18)
            let u = CGPoint(x: (b.x - a.x) / d, y: (b.y - a.y) / d), at = min(d * 0.22, 22)
            let m = CGPoint(x: a.x + u.x * at, y: a.y + u.y * at)
            path.addLines(between: [a, CGPoint(x: m.x - u.y * w, y: m.y + u.x * w), b, CGPoint(x: m.x + u.y * w, y: m.y - u.x * w)])
            path.closeSubpath()
        }
        let pose = model.activeRigPose ?? RigPose()
        for b in placed(rig) {
            let path = b.bone.id == model.selectedBone ? picked : plain
            draw(b.joint, b.tip, path)
            path.addEllipse(in: CGRect(x: b.tip.x - 5, y: b.tip.y - 5, width: 10, height: 10))
            if b.bone.parent == nil { path.addEllipse(in: CGRect(x: b.joint.x - 9, y: b.joint.y - 9, width: 18, height: 18)) }
            if model.tool == .pose && pose.pins.contains(b.bone.id) { pins.addRect(CGRect(x: b.tip.x - 6, y: b.tip.y - 6, width: 12, height: 12)) }
        }
        if case .newBone(let from, let to, _) = rigAction { draw(from.applying(art), to.applying(art), picked) }
        boneFill.path = plain
        bonePicked.path = picked
        bonePins.path = pins
        if model.tool == .weights { showHeat(rig) }
        return true
    }

    /// Tints the artwork by how strongly the picked bone holds it.
    private func showHeat(_ rig: Rig) {
        guard let bone = model.selectedBone, let l = model.activeLayer, let drawing = model.activeExposure?.drawing,
              let s = model.renderer.skin(rig, l, drawing: drawing, art: l.isVector ? model.document.vectors[drawing] : nil) else { return }
        let g = s.skin.cells, w = g.columns + 1, h = g.rows + 1
        let key = HeatKey(version: s.version, bone: bone)
        if heatKey != key {
            heatKey = key
            var px = Data(count: w * h * 4)
            for k in 0..<w * h where !s.skin.picks[k].isEmpty {
                let v = s.skin.weight(k, bone), a = 0.25 + 0.45 * v
                // Blue where it has no hold, through to red where it has all of it.
                for (i, c) in [v, 0.15 + 0.5 * v * (1 - v), 1 - v].enumerated() { px[k * 4 + i] = UInt8(min(255, max(0, c * a * 255))) }
                px[k * 4 + 3] = UInt8(a * 255)
            }
            heat.contents = PixelImage.make(px, width: w, height: h)
        }
        heat.isHidden = false
        heat.position = .zero
        heat.bounds = CGRect(x: 0, y: 0, width: CGFloat(w) * g.size, height: CGFloat(h) * g.size)
        heat.setAffineTransform(CGAffineTransform(translationX: g.x - g.size / 2, y: g.y - g.size / 2).concatenating(art))
    }
}
