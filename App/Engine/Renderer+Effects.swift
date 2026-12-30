import Metal
import simd

/// Mirrors the struct in Shaders.metal.
private struct EffectUniforms {
    var a = SIMD4<Float>(repeating: 0), b = SIMD4<Float>(repeating: 0)
    var c0 = SIMD4<Float>(repeating: 0), c1 = SIMD4<Float>(repeating: 0), c2 = SIMD4<Float>(repeating: 0)
    var kind: Int32 = 0
    var time: Float = 0
    var seed: UInt32 = 0
    var auxScale: Float = 1
}

/// Textures lent out for the steps in between, and handed back for the next effect.
@MainActor
final class TexturePool {
    private struct Shape: Hashable { var width: Int, height: Int, format: MTLPixelFormat }
    private let device: MTLDevice
    private var free: [Shape: [MTLTexture]] = [:]
    init(_ device: MTLDevice) { self.device = device }

    func take(_ w: Int, _ h: Int, _ format: MTLPixelFormat = .rgba8Unorm) -> MTLTexture? {
        if let t = free[Shape(width: w, height: h, format: format)]?.popLast() { return t }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite, .renderTarget]
        d.storageMode = .shared
        return device.makeTexture(descriptor: d)
    }
    func give(_ t: MTLTexture) { free[Shape(width: t.width, height: t.height, format: t.pixelFormat), default: []].append(t) }
    func empty() { free.removeAll() }
}

struct EffectPipelines {
    let place, shrink, line, rows, apply: MTLComputePipelineState

    init(_ device: MTLDevice, _ function: (String) throws -> MTLFunction) throws {
        func make(_ name: String) throws -> MTLComputePipelineState { try device.makeComputePipelineState(function: function(name)) }
        place = try make("placeLayer")
        shrink = try make("shrinkPicture")
        line = try make("blurLine")
        rows = try make("rowDistance")
        apply = try make("applyEffect")
    }
}

/// Runs a stack of effects over one texture.
@MainActor
struct EffectRunner {
    let commands: MTLCommandBuffer
    let pool: TexturePool
    let pipelines: EffectPipelines
    /// Movement during this frame, in pixels.
    var travel = SIMD2<Double>(0, 0)
    let frame: Int
    let fps: Int
    /// Finished pictures blur into their own edges; layers fade into nothing.
    let isPicture: Bool

    private func dispatch(_ p: MTLComputePipelineState, _ textures: [MTLTexture], size: MTLTexture, _ configure: (MTLComputeCommandEncoder) -> Void) {
        guard let e = commands.makeComputeCommandEncoder() else { return }
        e.setComputePipelineState(p)
        for (i, t) in textures.enumerated() { e.setTexture(t, index: i) }
        configure(e)
        let w = p.threadExecutionWidth, h = max(1, p.maxTotalThreadsPerThreadgroup / w)
        e.dispatchThreadgroups(MTLSize(width: (size.width + w - 1) / w, height: (size.height + h - 1) / h, depth: 1),
                               threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        e.endEncoding()
    }

    private func vector(_ e: MTLComputeCommandEncoder, _ v: SIMD4<Float>) {
        var v = v
        e.setBytes(&v, length: 16, index: 0)
    }

    /// A blurred copy, made small first when the blur is wide: it looks the same and costs far less.
    private func blurred(_ t: MTLTexture, size: Double, brighterThan: Double? = nil) -> (texture: MTLTexture, scale: Float)? {
        let spread = max(0.05, size / 2)
        let f = spread < 3 ? 1 : (spread < 6 ? 2 : (spread < 12 ? 4 : (spread < 24 ? 8 : 16)))
        let w = (t.width + f - 1) / f, h = (t.height + f - 1) / f
        let format: MTLPixelFormat = f == 1 ? .rgba8Unorm : .rgba16Float
        guard let a = pool.take(w, h, format), let b = pool.take(w, h, format) else { return nil }
        let held: Float = isPicture ? 1 : 0
        dispatch(pipelines.shrink, [t, a], size: a) { vector($0, SIMD4(Float(f), held, Float(brighterThan ?? 0), brighterThan == nil ? 0 : 1)) }
        let s = Float(spread) / Float(f)
        dispatch(pipelines.line, [a, b], size: b) { vector($0, SIMD4(1, 0, s, held)) }
        dispatch(pipelines.line, [b, a], size: a) { vector($0, SIMD4(0, 1, s, held)) }
        pool.give(b)
        return (a, 1 / Float(f))
    }

    /// Returns a texture on loan from the pool, or nil if nothing had to be done.
    func run(_ looks: [Effect.Resolved], on source: MTLTexture) -> MTLTexture? {
        var now = source
        for look in looks where !look.doesNothing {
            guard let next = apply(look, to: now) else { continue }
            if now !== source { pool.give(now) }
            now = next
        }
        return now === source ? nil : now
    }

    private func apply(_ v: Effect.Resolved, to t: MTLTexture) -> MTLTexture? {
        var u = EffectUniforms()
        u.b.w = isPicture ? 1 : 0
        u.time = Float(Double(frame) / Double(max(1, fps)))
        u.seed = UInt32(max(0, frame) / max(1, Int(v["hold"].rounded())))
        func color(_ i: Int) -> SIMD4<Float> { let c = v.color(i); return SIMD4(Float(c.r), Float(c.g), Float(c.b), 1) }
        (u.c0, u.c1, u.c2) = (color(0), color(1), color(2))
        func f(_ id: String) -> Float { Float(v[id]) }

        var aux: MTLTexture?
        var table = [Float](repeating: 0, count: 4)
        switch v.kind {
        case .blur:
            guard let b = blurred(t, size: v["size"]) else { return nil }
            (aux, u.auxScale, u.kind) = (b.texture, b.scale, 0)
        case .motionBlur:
            let r = v["angle"] * .pi / 180
            // Extra length always adds to the movement, whichever way that is heading.
            var x = cos(r) * v["length"], y = sin(r) * v["length"]
            let mx = travel.x * v["follow"], my = travel.y * v["follow"]
            if x * mx + y * my < 0 { x = -x; y = -y }
            x += mx; y += my
            guard hypot(x, y) >= 0.5 else { return nil }
            u.kind = 1
            u.a = SIMD4(Float(x), Float(y), 0, 0)
        case .glow:
            guard let b = blurred(t, size: v["size"]) else { return nil }
            (aux, u.auxScale, u.kind) = (b.texture, b.scale, 2)
            u.a.x = f("strength")
        case .bloom:
            guard let b = blurred(t, size: v["size"], brighterThan: v["threshold"]) else { return nil }
            (aux, u.auxScale, u.kind) = (b.texture, b.scale, 3)
            u.a.x = f("strength")
        case .shadow:
            guard let b = blurred(t, size: v["size"]) else { return nil }
            (aux, u.auxScale, u.kind) = (b.texture, b.scale, 4)
            let r = v["angle"] * .pi / 180
            u.a = SIMD4(Float(cos(r) * v["distance"]), Float(sin(r) * v["distance"]), f("opacity"), 0)
        case .outline:
            guard let rows = pool.take(t.width, t.height, .r16Float) else { return nil }
            dispatch(pipelines.rows, [t, rows], size: rows) { vector($0, SIMD4(f("width"), 0, 0, 0)) }
            (aux, u.kind) = (rows, 5)
            u.a.x = f("width")
        case .color: u.kind = 6; u.a = SIMD4(f("exposure"), f("contrast"), f("warmth"), f("tint"))
        case .hue: u.kind = 7; u.a = SIMD4(f("hue"), f("saturation"), f("lightness"), 0)
        case .levels, .curves: u.kind = 8; table = v.curveTable()
        case .gradientMap: u.kind = 9; u.a.x = f("amount")
        case .grain: u.kind = 10; u.a = SIMD4(f("amount"), f("size"), 0, 0)
        case .noise: u.kind = 11; u.a = SIMD4(f("amount"), f("size"), f("color"), 0)
        case .vignette: u.kind = 12; u.a = SIMD4(f("amount"), f("size"), 0, 0)
        case .aberration: u.kind = 13; u.a.x = f("amount")
        case .wave: u.kind = 14; u.a = SIMD4(f("amount"), f("length"), f("angle") * .pi / 180, f("speed"))
        case .wobble: u.kind = 15; u.a = SIMD4(f("amount"), f("size"), 0, 0)
        case .removeColor: u.kind = 16; u.a = SIMD4(f("tolerance"), f("soft"), 0, 0)
        }
        defer { if let aux { pool.give(aux) } }
        guard let out = pool.take(t.width, t.height) else { return nil }
        dispatch(pipelines.apply, [t, aux ?? t, out], size: out) { e in
            e.setBytes(&u, length: MemoryLayout<EffectUniforms>.stride, index: 0)
            table.withUnsafeBytes { e.setBytes($0.baseAddress!, length: $0.count, index: 1) }
        }
        return out
    }
}
