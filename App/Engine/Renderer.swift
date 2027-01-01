import CoreGraphics
import Foundation
import ImageIO
import Metal
import os
import QuartzCore
import simd

// These mirror the structs in Shaders.metal.
private struct BrushUniforms {
    var canvas: SIMD2<Float>
    var hardness: Float, roundness: Float, grain: Float, grainScale: Float, pixel: Float, pad: Float = 0
}
private struct PaintUniforms {
    var color: SIMD4<Float>
    var opacity: Float, wetEdge: Float, pad0: Float = 0, pad1: Float = 0
}
private struct LayerUniforms {
    var tint = SIMD4<Float>(repeating: 0)
    var axes = SIMD4<Float>(1, 0, 0, 1), origin = SIMD4<Float>(0, 0, 0, 1)
    var clipAxes = SIMD4<Float>(1, 0, 0, 1), clipOrigin = SIMD4<Float>(0, 0, 0, 1)
    var opacity: Float = 1
    var blend: Int32 = 0
    var clipped: Int32 = 0
    var pad: Int32 = 0
}
private struct SmearUniforms { var place: SIMD4<Float>, move: SIMD4<Float>, shape: SIMD4<Float>, region: SIMD4<Float> }
private struct CameraUniforms { var axes: SIMD4<Float>, origin: SIMD4<Float> }
private struct PlaceUniforms {
    var xAxis: SIMD4<Float>, yAxis: SIMD4<Float>, origin: SIMD4<Float>, canvas: SIMD4<Float>
}
private struct DisplayUniforms {
    var xAxis: SIMD4<Float>, yAxis: SIMD4<Float>, origin: SIMD4<Float>
    var canvas: SIMD4<Float>, flags: SIMD4<Float>, surround: SIMD4<Float>
}

extension CGAffineTransform {
    init(_ m: Affine) { self.init(a: m.a, b: m.b, c: m.c, d: m.d, tx: m.tx, ty: m.ty) }
    /// Average enlargement.
    var meanScale: CGFloat { sqrt(abs(a * d - b * c)) }
}

/// How a stroke or fill meets the drawing underneath.
struct Paint {
    enum Mode { case paint, erase, paintInsideAlpha }
    var color: RGBA
    var opacity: Double
    var wetEdge: Double = 0
    var mode: Mode
}

struct DisplayOptions {
    var gridSpacing: Double = 0
    var symmetry: Symmetry = .off
    var transparent = false
}

/// Owns the pixels: compressed tiles for every drawing, GPU textures for the
/// recently used ones, and all Metal work.
@MainActor
final class Renderer {
    enum SetupError: LocalizedError {
        case unavailable(String)
        var errorDescription: String? {
            if case .unavailable(let what) = self { return "The graphics engine could not start (\(what))." }
            return nil
        }
    }

    let device: MTLDevice
    let width: Int
    let height: Int
    let codec = LZ4Codec()
    private(set) var tiles: [UUID: TileMap] { didSet { revision += 1 } }
    /// Goes up whenever any drawing changes.
    private(set) var revision = 0
    /// Drawings changed since the last save.
    private(set) var unsaved: Set<UUID> = []

    private let queue: MTLCommandQueue
    private let stampPipeline: MTLRenderPipelineState
    private let paintPipelines: [Paint.Mode: MTLRenderPipelineState]
    private let placePipeline: MTLRenderPipelineState
    private let displayPipeline: MTLRenderPipelineState
    private let cameraPipeline: MTLRenderPipelineState
    private let meshPipeline: MTLRenderPipelineState
    private var picture: MTLTexture?
    private let compositePipeline: MTLComputePipelineState
    private let effectPipelines: EffectPipelines
    private let pool: TexturePool
    private let liftPipeline: MTLComputePipelineState
    private let smearPipeline: MTLComputePipelineState
    private let maskPipeline: MTLComputePipelineState
    private let swapPipeline: MTLComputePipelineState
    private var tips: [String: MTLTexture] = [:]
    private let noTip: MTLTexture

    private struct Cached { var texture: MTLTexture; var used: Int }
    private var cache: [UUID: Cached] = [:]
    private var useCounter = 0
    /// Drawings being unpacked in the background.
    private var warming: Set<UUID> = []
    private let cacheCapacity: Int

    private let ping: MTLTexture
    private let pong: MTLTexture
    private(set) var strokeMask: MTLTexture
    private var strokeBounds = CGRect.null
    /// Stands in for the active drawing while a stroke or transform is under way.
    private let live: MTLTexture
    private var liveLayer: UUID?
    /// Set instead when the live picture is a layer's mask.
    private var liveMask: UUID?
    /// Last smudge stamp on each side of the symmetry.
    private var smearFrom: [Stamp] = []
    private var lifted: MTLTexture?
    private var liftedRest: MTLTexture?
    private let zeroTile = [UInt8](repeating: 0, count: TileGrid.side * TileGrid.side * 4)

    init(width: Int, height: Int, tiles: [UUID: TileMap]) throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(), let library = device.makeDefaultLibrary() else {
            throw SetupError.unavailable("no Metal device")
        }
        self.device = device
        self.queue = queue
        self.width = width
        self.height = height
        self.tiles = tiles

        func function(_ name: String) throws -> MTLFunction {
            guard let f = library.makeFunction(name: name) else { throw SetupError.unavailable("missing \(name)") }
            return f
        }
        func pipeline(_ vertex: String, _ fragment: String, _ format: MTLPixelFormat,
                      blend: ((MTLRenderPipelineColorAttachmentDescriptor) -> Void)? = nil) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = try function(vertex)
            d.fragmentFunction = try function(fragment)
            let c = d.colorAttachments[0]!
            c.pixelFormat = format
            if let blend {
                c.isBlendingEnabled = true
                blend(c)
            }
            return try device.makeRenderPipelineState(descriptor: d)
        }
        let over: (MTLRenderPipelineColorAttachmentDescriptor) -> Void = {
            $0.sourceRGBBlendFactor = .one
            $0.sourceAlphaBlendFactor = .one
            $0.destinationRGBBlendFactor = .oneMinusSourceAlpha
            $0.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        stampPipeline = try pipeline("stampVertex", "stampFragment", .r16Float, blend: over)
        placePipeline = try pipeline("placeVertex", "placeFragment", .rgba8Unorm, blend: over)
        meshPipeline = try pipeline("meshVertex", "meshFragment", .rgba8Unorm, blend: over)
        cameraPipeline = try pipeline("fullVertex", "cameraFragment", .rgba8Unorm)
        displayPipeline = try pipeline("fullVertex", "displayFragment", .bgra8Unorm)
        paintPipelines = [
            .paint: try pipeline("fullVertex", "paintFragment", .rgba8Unorm, blend: over),
            .erase: try pipeline("fullVertex", "paintFragment", .rgba8Unorm) {
                $0.sourceRGBBlendFactor = .zero
                $0.sourceAlphaBlendFactor = .zero
                $0.destinationRGBBlendFactor = .oneMinusSourceAlpha
                $0.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            },
            .paintInsideAlpha: try pipeline("fullVertex", "paintFragment", .rgba8Unorm) {
                $0.sourceRGBBlendFactor = .destinationAlpha
                $0.sourceAlphaBlendFactor = .zero
                $0.destinationRGBBlendFactor = .oneMinusSourceAlpha
                $0.destinationAlphaBlendFactor = .one
            },
        ]
        effectPipelines = try EffectPipelines(device, function)
        pool = TexturePool(device)
        compositePipeline = try device.makeComputePipelineState(function: function("compositeLayer"))
        liftPipeline = try device.makeComputePipelineState(function: function("liftSelection"))

        smearPipeline = try device.makeComputePipelineState(function: function("smearStamp"))
        maskPipeline = try device.makeComputePipelineState(function: function("maskLayer"))
        swapPipeline = try device.makeComputePipelineState(function: function("swapMask"))
        guard let blank = Renderer.makeTexture(device, 1, 1, .r8Unorm) else { throw SetupError.unavailable("not enough memory") }
        noTip = blank

        func texture(_ format: MTLPixelFormat) throws -> MTLTexture {
            guard let t = Renderer.makeTexture(device, width, height, format) else { throw SetupError.unavailable("not enough memory") }
            return t
        }
        ping = try texture(.rgba8Unorm)
        pong = try texture(.rgba8Unorm)
        live = try texture(.rgba8Unorm)
        strokeMask = try texture(.r16Float)

        // Leave most memory alone: iPadOS closes apps that take too much.
        #if targetEnvironment(simulator)
        let available = 1_500_000_000
        #else
        let available = Int(os_proc_available_memory())
        #endif
        // Vector and bent pictures may add over half as much again on top of this.
        cacheCapacity = max(8, min(available / 5, 2_000_000_000) / (width * height * 4))
    }

    nonisolated private static func makeTexture(_ device: MTLDevice, _ w: Int, _ h: Int, _ format: MTLPixelFormat) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite, .renderTarget]
        d.storageMode = .shared
        return device.makeTexture(descriptor: d)
    }

    // MARK: Drawings

    func isEmpty(_ drawing: UUID) -> Bool { tiles[drawing]?.isEmpty ?? true }

    func takeUnsaved() -> [UUID: TileMap] {
        defer { unsaved.removeAll() }
        return Dictionary(uniqueKeysWithValues: unsaved.map { ($0, tiles[$0] ?? [:]) })
    }
    /// Puts drawings back in line after a failed save.
    func markUnsaved(_ ids: some Sequence<UUID>) { unsaved.formUnion(ids) }

    /// Tiles are immutable, so a copy costs nothing until one side changes.
    func copyDrawing(from source: UUID, to target: UUID) { setTiles(tiles[source] ?? [:], for: target) }

    func setTiles(_ map: TileMap, for drawing: UUID) {
        tiles[drawing] = map
        cache[drawing] = nil
        unsaved.insert(drawing)
    }

    func trimCache() {
        for (id, _) in cache.sorted(by: { $0.value.used < $1.value.used }).prefix(cache.count * 3 / 4) { cache[id] = nil }
        dropOldVectors(keeping: 2)
        bent.removeAll()
        styled.removeAll()
        forgetUnder()
        pool.empty()
    }

    /// nil when nothing has been drawn.
    private func texture(for drawing: UUID) -> MTLTexture? {
        useCounter += 1
        if cache[drawing] != nil {
            cache[drawing]!.used = useCounter
            return cache[drawing]!.texture
        }
        guard let map = tiles[drawing], !map.isEmpty else { return nil }
        return load(map, as: drawing)
    }

    private func load(_ map: TileMap, as drawing: UUID) -> MTLTexture? {
        makeRoom()
        guard let t = Self.makeTexture(device, width, height, .rgba8Unorm) else { return nil }
        Self.unpack(map, into: t, codec)
        useCounter += 1
        cache[drawing] = Cached(texture: t, used: useCounter)
        return t
    }

    /// True if a drawing is in memory, or there is nothing to load.
    func isReady(_ drawing: UUID) -> Bool {
        guard cache[drawing] == nil else { return true }
        return tiles[drawing]?.isEmpty ?? true
    }

    /// Unpacks a whole drawing, sharing the tiles out between the processor's cores.
    nonisolated private static func unpack(_ map: TileMap, into t: MTLTexture, _ codec: TileCodec) {
        let w = t.width, h = t.height, blank = Data(count: TileGrid.side * TileGrid.side * 4)
        if let photo = map[.photo] {
            let page = PixelImage.page(photo, width: w, height: h) ?? Data(count: w * h * 4)
            page.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: w * 4) }
            return
        }
        let keys = TileGrid.keys(in: CGRect(x: 0, y: 0, width: w, height: h), width: w, height: h)
        DispatchQueue.concurrentPerform(iterations: keys.count) { n in
            let key = keys[n], s = TileGrid.size(of: key, width: w, height: h)
            let raw = map[key].flatMap { codec.unpack($0, size: s.w * s.h * 4) } ?? blank
            raw.withUnsafeBytes {
                t.replace(region: MTLRegionMake2D(key.x * TileGrid.side, key.y * TileGrid.side, s.w, s.h), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: s.w * 4)
            }
        }
    }

    /// Gets a drawing ready without holding anything up. False if enough are already on their way.
    func warm(_ drawing: UUID) -> Bool {
        if warming.contains(drawing) { return true }
        guard warming.count < 6 else { return false }
        guard let map = tiles[drawing], !map.isEmpty, cache[drawing] == nil else { return true }
        warming.insert(drawing)
        let device = device, codec = codec, w = width, h = height, started = revision
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let t = Self.makeTexture(device, w, h, .rgba8Unorm)
            if let t { Self.unpack(map, into: t, codec) }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.warmed(drawing, t, started) } }
        }
        return true
    }
    private func warmed(_ drawing: UUID, _ t: MTLTexture?, _ started: Int) {
        warming.remove(drawing)
        // Drawn on in the meantime, or needed so soon that it was loaded already.
        guard let t, started == revision, cache[drawing] == nil else { return }
        makeRoom()
        useCounter += 1
        cache[drawing] = Cached(texture: t, used: useCounter)
    }
    private func makeRoom() {
        while cache.count >= cacheCapacity, let oldest = cache.min(by: { $0.value.used < $1.value.used })?.key { cache[oldest] = nil }
    }

    /// How many drawings to have ready at once without pushing out the ones on screen.
    var readyLimit: Int { max(4, cacheCapacity / 2) }

    /// Loads drawings ahead of playback, as far as memory allows.
    func prewarm(_ drawings: [UUID]) {
        for id in drawings.prefix(max(0, cacheCapacity - 4)) { _ = texture(for: id) }
    }

    private var canvasRect: CGRect { CGRect(x: 0, y: 0, width: width, height: height) }

    private func region(_ key: TileKey) -> (MTLRegion, Int, Int) {
        let s = TileGrid.size(of: key, width: width, height: height)
        return (MTLRegionMake2D(key.x * TileGrid.side, key.y * TileGrid.side, s.w, s.h), s.w * 4, s.w * s.h * 4)
    }

    private func upload(_ packed: Data?, _ key: TileKey, to t: MTLTexture) {
        let (region, row, bytes) = region(key)
        if let packed, let raw = codec.unpack(packed, size: bytes) {
            raw.withUnsafeBytes { t.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: row) }
        } else {
            zeroTile.withUnsafeBytes { t.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: row) }
        }
    }

    private func download(_ key: TileKey, from t: MTLTexture) -> Data? {
        let (region, row, bytes) = region(key)
        var raw = Data(count: bytes)
        raw.withUnsafeMutableBytes { t.getBytes($0.baseAddress!, bytesPerRow: row, from: region, mipmapLevel: 0) }
        let blank = raw.withUnsafeBytes { p in p.bindMemory(to: UInt32.self).allSatisfy { $0 == 0 } }
        return blank ? nil : codec.pack(raw)
    }

    /// Reads changed tiles back from the GPU and records what they were before.
    private func recordChange(_ drawing: UUID, in t: MTLTexture, rect: CGRect) -> PixelPatch? {
        var patch = PixelPatch(drawing: drawing, before: [:], after: [:])
        var map = tiles[drawing] ?? [:]
        for key in TileGrid.keys(in: rect, width: width, height: height) {
            let old = map[key], new = download(key, from: t)
            guard old != new else { continue }
            patch.before.updateValue(old, forKey: key)
            patch.after.updateValue(new, forKey: key)
            map[key] = new
        }
        guard !patch.after.isEmpty else { return nil }
        tiles[drawing] = map
        unsaved.insert(drawing)
        return patch
    }

    func apply(_ patch: PixelPatch, undo: Bool) {
        let source = undo ? patch.before : patch.after
        for (key, value) in source {
            tiles[patch.drawing, default: [:]][key] = value
            if let t = cache[patch.drawing]?.texture { upload(value, key, to: t) }
        }
        unsaved.insert(patch.drawing)
    }

    // MARK: Strokes

    func beginStroke() {
        strokeBounds = .null
        let pass = MTLRenderPassDescriptor()
        clear(pass, strokeMask)
        run { $0.makeRenderCommandEncoder(descriptor: pass)?.endEncoding() }
    }

    func add(_ stamps: [Stamp], brush: Brush) {
        guard !stamps.isEmpty else { return }
        let data = stamps.map { s -> (SIMD4<Float>, SIMD4<Float>) in
            let r = s.size / 2 + 2
            strokeBounds = strokeBounds.union(CGRect(x: s.x - r * 1.42, y: s.y - r * 1.42, width: r * 2.84, height: r * 2.84))
            return (SIMD4(Float(s.x), Float(s.y), Float(s.size), Float(s.angle)), SIMD4(Float(s.flow), 0, 0, 0))
        }
        guard let buffer = data.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }) else { return }
        var u = BrushUniforms(canvas: SIMD2(Float(width), Float(height)), hardness: Float(brush.hardness), roundness: Float(brush.roundness),
                              grain: Float(brush.grain), grainScale: Float(brush.grainScale), pixel: brush.isPixel ? 1 : 0)
        let tip = tipTexture(brush.tip)
        if tip != nil { u.pad = 1 }
        let pass = MTLRenderPassDescriptor()
        keep(pass, strokeMask)
        run { commands in
            guard let e = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
            e.setRenderPipelineState(stampPipeline)
            e.setVertexBuffer(buffer, offset: 0, index: 0)
            e.setVertexBytes(&u, length: MemoryLayout<BrushUniforms>.stride, index: 1)
            e.setFragmentBytes(&u, length: MemoryLayout<BrushUniforms>.stride, index: 1)
            e.setFragmentTexture(tip ?? noTip, index: 0)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: stamps.count)
            e.endEncoding()
        }
    }

    /// Shows the unfinished stroke on its layer without touching the drawing.
    func previewStroke(on drawing: UUID?, layer: UUID, isMask: Bool = false, paint: Paint) {
        let base = drawing.flatMap { texture(for: $0) }
        run { commands in
            fill(live, from: base, commands)
            encode(paint, mask: strokeMask, into: live, commands)
        }
        setLive(layer, isMask)
    }

    private func setLive(_ layer: UUID, _ isMask: Bool) {
        liveLayer = isMask ? nil : layer
        liveMask = isMask ? layer : nil
    }

    func endPreview() {
        liveLayer = nil
        liveMask = nil
    }

    // MARK: Smudge and blur

    /// These change the picture as they go, so they work straight on the live copy.
    func beginSmear(on drawing: UUID, layer: UUID, isMask: Bool) {
        strokeBounds = .null
        smearFrom = []
        let base = texture(for: drawing)
        run { fill(live, from: base, $0) }
        setLive(layer, isMask)
    }

    /// `sides` stamps belong together, one for each side of the symmetry.
    func smear(_ stamps: [Stamp], sides: Int, brush: Brush, keepsAlpha: Bool) {
        guard !stamps.isEmpty, let scratch = pool.take(width, height) else { return }
        let tip = tipTexture(brush.tip)
        run { commands in
            for (i, s) in stamps.enumerated() {
                let side = i % max(1, sides)
                let from = side < smearFrom.count ? smearFrom[side] : nil
                if side < smearFrom.count { smearFrom[side] = s } else { smearFrom.append(s) }
                let dx = s.x - (from?.x ?? s.x), dy = s.y - (from?.y ?? s.y)
                if brush.kind == .smudge, hypot(dx, dy) < 0.01 { continue }
                let r = s.size * 0.72 + 2
                let area = CGRect(x: s.x - r, y: s.y - r, width: r * 2, height: r * 2).integral.intersection(canvasRect)
                guard !area.isNull, area.width >= 1, area.height >= 1 else { continue }
                strokeBounds = strokeBounds.union(area)
                // Blur looks up to 16 pixels away; smudge as far as it moved.
                let reach = brush.kind == .blur ? 18 : max(abs(dx), abs(dy)) + 2
                let source = area.insetBy(dx: -reach, dy: -reach).integral.intersection(canvasRect)
                let corner = MTLOrigin(x: Int(source.minX), y: Int(source.minY), z: 0)
                let blit = commands.makeBlitCommandEncoder()
                blit?.copy(from: live, sourceSlice: 0, sourceLevel: 0, sourceOrigin: corner, sourceSize: MTLSize(width: Int(source.width), height: Int(source.height), depth: 1),
                           to: scratch, destinationSlice: 0, destinationLevel: 0, destinationOrigin: corner)
                blit?.endEncoding()
                var u = SmearUniforms(place: SIMD4(Float(s.x), Float(s.y), Float(s.size), Float(s.angle)),
                                      move: SIMD4(Float(dx), Float(dy), Float(s.flow * brush.opacity), brush.kind == .blur ? 1 : 0),
                                      shape: SIMD4(Float(brush.hardness), Float(brush.roundness), keepsAlpha ? 1 : 0, tip == nil ? 0 : 1),
                                      region: SIMD4(Float(area.minX), Float(area.minY), Float(area.width), Float(area.height)))
                guard let e = commands.makeComputeCommandEncoder() else { continue }
                e.setComputePipelineState(smearPipeline)
                for (n, t) in [scratch, live, tip ?? noTip].enumerated() { e.setTexture(t, index: n) }
                e.setBytes(&u, length: MemoryLayout<SmearUniforms>.stride, index: 0)
                let w = smearPipeline.threadExecutionWidth, h = max(1, smearPipeline.maxTotalThreadsPerThreadgroup / w)
                e.dispatchThreadgroups(MTLSize(width: (Int(area.width) + w - 1) / w, height: (Int(area.height) + h - 1) / h, depth: 1),
                                       threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
                e.endEncoding()
            }
        }
        pool.give(scratch)
    }

    func commitSmear(to drawing: UUID) -> PixelPatch? {
        defer { endPreview() }
        guard !strokeBounds.isNull, let t = texture(for: drawing) else { return nil }
        run(wait: true) { fill(t, from: live, $0) }
        return recordChange(drawing, in: t, rect: strokeBounds)
    }

    private func tipTexture(_ name: String?) -> MTLTexture? {
        guard let name else { return nil }
        if let t = tips[name] { return t }
        guard let cover = BrushTips.cover(name) else { return nil }
        let side = BrushTip.side
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: side, height: side, mipmapped: true)
        d.usage = [.shaderRead]
        d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        cover.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: side) }
        run { let e = $0.makeBlitCommandEncoder(); e?.generateMipmaps(for: t); e?.endEncoding() }
        tips[name] = t
        return t
    }

    /// One drawing by itself, for making a brush tip.
    func picture(of drawing: UUID) -> CGImage? {
        guard let t = texture(for: drawing) else { return nil }
        return PixelImage.make(Data(read(t)), width: width, height: height)
    }

    // MARK: Masks

    /// Shows what was hidden and hides what was shown.
    func swapMask(_ drawing: UUID) -> PixelPatch? {
        guard let t = texture(for: drawing) ?? load([:], as: drawing), let other = pool.take(width, height) else { return nil }
        run(wait: true) { commands in
            compute(commands, swapPipeline, [t, other]) { _ in }
            fill(t, from: other, commands)
        }
        pool.give(other)
        return recordChange(drawing, in: t, rect: canvasRect)
    }

    /// A layer with its mask applied, in place on the page. Nil when there is nothing to hide.
    private func masked(_ source: MTLTexture, _ axes: SIMD4<Float>, _ origin: SIMD4<Float>, _ doc: AnimDocument, _ layer: AnimLayer, _ frame: Int, _ space: CGAffineTransform,
                        _ commands: MTLCommandBuffer) -> MTLTexture? {
        guard let mask = layer.mask, mask.isOn, let cover = maskPicture(layer, mask), let out = pool.take(width, height),
              let at = placement(CGAffineTransform(doc.layerMatrix(layer, at: Double(frame))).concatenating(space)) else { return nil }
        var u = LayerUniforms(axes: axes, origin: origin, clipAxes: at.axes, clipOrigin: at.origin)
        compute(commands, maskPipeline, [source, cover, out]) { $0.setBytes(&u, length: MemoryLayout<LayerUniforms>.stride, index: 0) }
        return out
    }

    private func maskPicture(_ layer: AnimLayer, _ mask: LayerMask) -> MTLTexture? { liveMask == layer.id ? live : texture(for: mask.drawing) }

    func commitStroke(to drawing: UUID, paint: Paint) -> PixelPatch? {
        defer { endPreview() }
        guard !strokeBounds.isNull else { return nil }
        return commit(paint, mask: strokeMask, rect: strokeBounds, to: drawing)
    }

    /// Paints through a mask of `width * height` bytes, as used by the fill tool.
    func fill(mask: [UInt8], bounds: CGRect, drawing: UUID, paint: Paint) -> PixelPatch? {
        guard let t = maskTexture(mask) else { return nil }
        return commit(paint, mask: t, rect: bounds, to: drawing)
    }

    private func maskTexture(_ bytes: [UInt8]) -> MTLTexture? {
        guard bytes.count == width * height, let t = Self.makeTexture(device, width, height, .r8Unorm) else { return nil }
        bytes.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: width) }
        return t
    }

    private func commit(_ paint: Paint, mask: MTLTexture, rect: CGRect, to drawing: UUID) -> PixelPatch? {
        guard let t = texture(for: drawing) ?? load([:], as: drawing) else { return nil }
        run(wait: true) { encode(paint, mask: mask, into: t, $0) }
        return recordChange(drawing, in: t, rect: rect)
    }

    private func encode(_ paint: Paint, mask: MTLTexture, into target: MTLTexture, _ commands: MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        keep(pass, target)
        guard let e = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        var u = PaintUniforms(color: SIMD4(Float(paint.color.r), Float(paint.color.g), Float(paint.color.b), 1),
                              opacity: Float(paint.opacity), wetEdge: Float(paint.wetEdge))
        e.setRenderPipelineState(paintPipelines[paint.mode]!)
        e.setFragmentBytes(&u, length: MemoryLayout<PaintUniforms>.stride, index: 0)
        e.setFragmentTexture(mask, index: 0)
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        e.endEncoding()
    }

    // MARK: Lasso and transform

    /// Lifts the area inside `path`. Returns the bounds of the lifted area, or nil if it holds no paint.
    func lift(_ path: CGPath, from drawing: UUID) -> CGRect? {
        guard let source = texture(for: drawing) else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height)
        let drawn: Bool = bytes.withUnsafeMutableBytes { p in
            guard let c = CGContext(data: p.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            c.translateBy(x: 0, y: CGFloat(height))
            c.scaleBy(x: 1, y: -1)
            c.setFillColor(gray: 1, alpha: 1)
            c.addPath(path)
            c.fillPath()
            return true
        }
        guard drawn, let mask = maskTexture(bytes),
              let up = Self.makeTexture(device, width, height, .rgba8Unorm),
              let rest = Self.makeTexture(device, width, height, .rgba8Unorm) else { return nil }
        run(wait: true) { compute($0, liftPipeline, [source, mask, up, rest]) { _ in } }
        guard let bounds = paintBounds(of: up, near: path.boundingBox) else { return nil }
        lifted = up
        liftedRest = rest
        return bounds
    }

    private func paintBounds(of t: MTLTexture, near rect: CGRect) -> CGRect? {
        let r = rect.insetBy(dx: -1, dy: -1).integral.intersection(canvasRect)
        guard !r.isNull, r.width >= 1, r.height >= 1 else { return nil }
        let w = Int(r.width), h = Int(r.height)
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { t.getBytes($0.baseAddress!, bytesPerRow: w * 4, from: MTLRegionMake2D(Int(r.minX), Int(r.minY), w, h), mipmapLevel: 0) }
        var x0 = w, x1 = -1, y0 = h, y1 = -1
        for y in 0..<h {
            for x in 0..<w where px[(y * w + x) * 4 + 3] != 0 {
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
            }
        }
        guard x1 >= 0 else { return nil }
        return CGRect(x: r.minX + CGFloat(x0), y: r.minY + CGFloat(y0), width: CGFloat(x1 - x0 + 1), height: CGFloat(y1 - y0 + 1))
    }

    func previewTransform(_ transform: CGAffineTransform, layer: UUID) {
        run { place(transform, into: live, $0) }
        setLive(layer, false)
    }

    /// Passing nil deletes the lifted area.
    func commitTransform(_ transform: CGAffineTransform?, to drawing: UUID) -> PixelPatch? {
        defer { cancelTransform() }
        guard lifted != nil, let t = texture(for: drawing) ?? load([:], as: drawing) else { return nil }
        run(wait: true) { place(transform, into: t, $0) }
        return recordChange(drawing, in: t, rect: canvasRect)
    }

    /// The lifted area as RGBA pixels, before it was moved.
    func liftedPixels(_ r: CGRect) -> Data? {
        guard let lifted, r.width >= 1, r.height >= 1 else { return nil }
        let w = Int(r.width), h = Int(r.height)
        var px = Data(count: w * h * 4)
        px.withUnsafeMutableBytes { lifted.getBytes($0.baseAddress!, bytesPerRow: w * 4, from: MTLRegionMake2D(Int(r.minX), Int(r.minY), w, h), mipmapLevel: 0) }
        return px
    }

    /// Holds new pixels over a drawing, ready to be moved and put down. `rect` has to lie on the page.
    func float(_ pixels: Data, at rect: CGRect, over drawing: UUID?) -> Bool {
        let w = Int(rect.width), h = Int(rect.height)
        guard canvasRect.contains(rect), pixels.count == w * h * 4,
              let up = Self.makeTexture(device, width, height, .rgba8Unorm),
              let rest = Self.makeTexture(device, width, height, .rgba8Unorm) else { return false }
        let base = drawing.flatMap { texture(for: $0) }
        run(wait: true) { commands in
            fill(up, from: nil, commands)
            fill(rest, from: base, commands)
        }
        pixels.withUnsafeBytes { up.replace(region: MTLRegionMake2D(Int(rect.minX), Int(rect.minY), w, h), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: w * 4) }
        lifted = up
        liftedRest = rest
        return true
    }

    func cancelTransform() {
        lifted = nil
        liftedRest = nil
        endPreview()
    }

    private func place(_ transform: CGAffineTransform?, into target: MTLTexture, _ commands: MTLCommandBuffer) {
        guard let lifted, let liftedRest else { return }
        fill(target, from: liftedRest, commands)
        guard let m = transform else { return }
        let pass = MTLRenderPassDescriptor()
        keep(pass, target)
        guard let e = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        // A plain move by whole pixels must not blur the line.
        let isShift = m.a == 1 && m.d == 1 && m.b == 0 && m.c == 0
        let tx = isShift ? m.tx.rounded() : m.tx, ty = isShift ? m.ty.rounded() : m.ty
        var u = PlaceUniforms(xAxis: SIMD4(Float(m.a), Float(m.b), 0, 0), yAxis: SIMD4(Float(m.c), Float(m.d), 0, 0),
                              origin: SIMD4(Float(tx), Float(ty), 0, 0), canvas: SIMD4(Float(width), Float(height), isShift ? 1 : 0, 0))
        e.setRenderPipelineState(placePipeline)
        e.setVertexBytes(&u, length: MemoryLayout<PlaceUniforms>.stride, index: 0)
        e.setFragmentBytes(&u, length: MemoryLayout<PlaceUniforms>.stride, index: 0)
        e.setFragmentTexture(lifted, index: 0)
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        e.endEncoding()
    }

    // MARK: Compositing

    /// Draws every visible layer at `frame`. Onion skins go just under the active layer.
    /// `space` shifts the whole page, which lets the fill tool look at it from inside a moved layer.
    @discardableResult
    func composite(_ doc: AnimDocument, frame: Int, activeLayer: UUID? = nil, onion: OnionSettings? = nil,
                   background: Bool = true, space: CGAffineTransform = .identity, restingRig: UUID? = nil, effects: Bool = true, editingMask: UUID? = nil, wait: Bool = false) -> MTLTexture {
        self.restingRig = restingRig
        var borrowed: [MTLTexture] = []
        defer { borrowed.forEach(pool.give) }
        var target = ping, spare = pong
        // While one layer is being worked on, everything under it stays the same, so it is put together once and kept.
        // Inside a group that gets its own page, that means everything under the group.
        var below = space.isIdentity ? activeLayer.flatMap { doc.index(of: $0) } ?? 0 : 0
        if below > 0, let g = doc.group(of: doc.layers[below]), doc.isolates(g, at: Double(frame), effects: effects) { below = doc.layers.firstIndex { $0.group == g.id } ?? below }
        var underKey: UnderKey?, isKept = false, keepsNow = false
        if below > 1, doc.layers[..<below].allSatisfy({ $0.id != liveLayer && $0.id != liveMask && $0.id != vectorSketch?.layer }) {
            let layers = Array(doc.layers[..<below])
            let key = UnderKey(layers: layers, groups: doc.groups, art: layers.map { l in l.exposure(at: frame).flatMap { doc.vectors[$0.drawing] } }, rigs: doc.rigs, frame: frame, fps: doc.fps,
                               background: background && !doc.transparentBackground ? doc.background : nil, effects: effects, restingRig: restingRig, revision: revision)
            isKept = key == under?.key && under?.isFilled == true
            // Copying costs a little, so wait until the same picture is asked for twice.
            keepsNow = !isKept && key == under?.key
            underKey = key
        }
        if let underKey, !isKept, !keepsNow { under = Under(key: underKey, texture: under?.texture ?? pool.take(width, height), isFilled: false) }
        if underKey == nil { keepsNow = false }
        if isKept, let t = under?.texture { (target, spare) = (t, ping) } else { isKept = false }
        composites += 1
        if isKept { shortcuts += 1 }
        run(wait: wait) { commands in
            let pass = MTLRenderPassDescriptor()
            if !isKept {
            clear(pass, target)
            if background && !doc.transparentBackground {
                let b = doc.background
                pass.colorAttachments[0].clearColor = MTLClearColor(red: b.r, green: b.g, blue: b.b, alpha: 1)
            }
            commands.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
            }

            @MainActor func blend(_ source: MTLTexture, clip: MTLTexture?, _ uniforms: LayerUniforms) {
                var u = uniforms
                compute(commands, compositePipeline, [target, source, clip ?? source, spare]) {
                    $0.setBytes(&u, length: MemoryLayout<LayerUniforms>.stride, index: 0)
                }
                swap(&target, &spare)
                // The kept picture is only ever read.
                if isKept, spare === under?.texture { spare = pong }
            }

            // A group with effects, a fade or a blend of its own is put together on a separate page first.
            var open: LayerGroup?, outer = (target, spare)
            @MainActor func closeGroup() {
                guard let g = open else { return }
                open = nil
                let inner = (target, spare)
                (target, spare) = outer
                var picture = inner.0
                let looks = effects ? (g.effects ?? []).filter(\.isOn).map { $0.at(Double(frame)) }.filter { !$0.doesNothing } : []
                if !looks.isEmpty {
                    let moved = looks.contains { $0.kind == .motionBlur } ? doc.travel(group: g, at: Double(frame)) : (x: 0, y: 0)
                    let runner = EffectRunner(commands: commands, pool: pool, pipelines: effectPipelines, travel: SIMD2(moved.x, moved.y), frame: frame, fps: doc.fps, isPicture: false)
                    if let t = runner.run(looks, on: picture) {
                        picture = t
                        borrowed.append(t)
                    }
                }
                blend(picture, clip: nil, LayerUniforms(opacity: Float(doc.groupOpacity(g, at: Double(frame))), blend: Int32(g.blend.rawValue)))
                borrowed += [inner.0, inner.1]
            }

            for (i, layer) in doc.layers.enumerated() {
                if isKept && i < below { continue }
                if open != nil, open?.id != layer.group { closeGroup() }
                if keepsNow, i == below, let t = under?.texture {
                    fill(t, from: target, commands)
                    under?.isFilled = true
                }
                guard doc.isShown(layer) else { continue }
                if open == nil, let g = doc.group(of: layer), doc.isolates(g, at: Double(frame), effects: effects),
                   let page = pool.take(width, height), let other = pool.take(width, height) {
                    let blank = MTLRenderPassDescriptor()
                    clear(blank, page)
                    commands.makeRenderCommandEncoder(descriptor: blank)?.endEncoding()
                    outer = (target, spare)
                    (target, spare) = (page, other)
                    open = g
                }
                if let onion, onion.isOn, layer.id == activeLayer {
                    let near = onionFrames(doc, layer, frame, onion)
                    for (skins, color) in [(near.previous, onion.previousColor), (near.next, onion.nextColor)] {
                        for (step, skin) in skins.enumerated().reversed() {
                            guard let d = drawn(doc, layer, skin, space, isSkin: true) else { continue }
                            blend(d.texture, clip: nil, LayerUniforms(tint: SIMD4(Float(color.r), Float(color.g), Float(color.b), 0.85),
                                                                      axes: d.axes, origin: d.origin,
                                                                      opacity: Float(onion.opacity(step: step, of: skins.count))))
                        }
                    }
                }
                let sketch = vectorSketch?.layer == layer.id ? vectorSketch?.texture : nil
                guard layer.opacity > 0 else { continue }
                let source = drawn(doc, layer, frame, space)
                guard source != nil || sketch != nil else { continue }
                let fade = layer.motion?.pose(at: Double(frame)).opacity ?? 1
                var u = LayerUniforms(opacity: Float(layer.opacity * fade), blend: Int32(layer.blend.rawValue))
                var clip: MTLTexture?
                if let base = doc.clipBase(of: i) {
                    guard doc.isShown(doc.layers[base]), let d = drawn(doc, doc.layers[base], frame, space) else { continue }
                    clip = d.texture
                    u.clipped = 1
                    u.clipAxes = d.axes
                    u.clipOrigin = d.origin
                    if let m = masked(d.texture, d.axes, d.origin, doc, doc.layers[base], frame, space, commands) {
                        borrowed.append(m)
                        clip = m
                        u.clipAxes = SIMD4(1, 0, 0, 1)
                        u.clipOrigin = SIMD4(0, 0, 0, 1)
                    }
                }
                if let source {
                    var picture = source.texture
                    // Effects and masks work on the page, so after either one the layer is already in place.
                    if effects, let t = styledTexture(doc, layer, frame, source.texture, source.axes, source.origin, commands) { picture = t } else {
                        u.axes = source.axes
                        u.origin = source.origin
                    }
                    if let m = masked(picture, u.axes, u.origin, doc, layer, frame, space, commands) {
                        borrowed.append(m)
                        picture = m
                        u.axes = SIMD4(1, 0, 0, 1)
                        u.origin = SIMD4(0, 0, 0, 1)
                    }
                    blend(picture, clip: clip, u)
                }
                if let sketch {
                    u.axes = SIMD4(1, 0, 0, 1)
                    u.origin = SIMD4(0, 0, 0, 1)
                    blend(sketch, clip: clip, u)
                }
            }
            closeGroup()
            // A red film over whatever the mask being painted hides.
            if let editingMask, let l = doc.layers.first(where: { $0.id == editingMask }), let mask = l.mask, let cover = maskPicture(l, mask),
               let at = placement(CGAffineTransform(doc.layerMatrix(l, at: Double(frame))).concatenating(space)) {
                blend(cover, clip: nil, LayerUniforms(tint: SIMD4(0.93, 0.25, 0.22, 1), axes: at.axes, origin: at.origin, opacity: 0.42))
            }
        }
        return target
    }

    /// Everything the picture under the active layer depends on.
    private struct UnderKey: Equatable {
        var layers: [AnimLayer]
        var groups: [LayerGroup]?
        var art: [VectorArt?]
        var rigs: [Rig]?
        var frame: Int, fps: Int
        var background: RGBA?
        var effects: Bool
        var restingRig: UUID?
        var revision: Int
    }
    private struct Under { var key: UnderKey; var texture: MTLTexture?; var isFilled: Bool }
    private var under: Under?
    /// How often a picture was needed, and how often most of it was already done.
    private(set) var composites = 0
    private(set) var shortcuts = 0
    /// Forgets the kept picture, to compare with a fresh one.
    func forgetUnder() {
        if let t = under?.texture { pool.give(t) }
        under = nil
    }

    /// Shader values for a layer matrix, or nil if it is squashed to nothing.
    private func placement(_ m: CGAffineTransform) -> (axes: SIMD4<Float>, origin: SIMD4<Float>)? {
        if m.isIdentity { return (SIMD4(1, 0, 0, 1), SIMD4(0, 0, 0, 1)) }
        guard abs(m.a * m.d - m.b * m.c) > 1e-6 else { return nil }
        let i = m.inverted()
        let shrink = max(hypot(i.a, i.b), hypot(i.c, i.d))
        return (SIMD4(Float(i.a), Float(i.b), Float(i.c), Float(i.d)), SIMD4(Float(i.tx), Float(i.ty), 1, Float(shrink)))
    }

    /// The finished picture: the page itself, or what the camera sees of it.
    func throughCamera(_ page: MTLTexture, _ doc: AnimDocument, frame: Int, wait: Bool = false) -> MTLTexture {
        guard let camera = doc.camera else { return page }
        if picture?.width != camera.width || picture?.height != camera.height {
            picture = Self.makeTexture(device, camera.width, camera.height, .rgba8Unorm)
        }
        guard let picture else { return page }
        let m = doc.viewMatrix(at: Double(frame)) ?? camera.matrix(at: Double(frame), fps: doc.fps, canvasWidth: Double(width), canvasHeight: Double(height))
        var u = CameraUniforms(axes: SIMD4(Float(m.a), Float(m.b), Float(m.c), Float(m.d)),
                               origin: SIMD4(Float(m.tx), Float(m.ty), 0, Float(hypot(m.a, m.b))))
        let pass = MTLRenderPassDescriptor()
        clear(pass, picture)
        run(wait: wait) { commands in
            guard let e = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
            e.setRenderPipelineState(cameraPipeline)
            e.setFragmentBytes(&u, length: MemoryLayout<CameraUniforms>.stride, index: 0)
            e.setFragmentTexture(page, index: 0)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            e.endEncoding()
        }
        return picture
    }

    /// Box around everything painted in a drawing, for the move tool's handles.
    func bounds(of drawing: UUID) -> CGRect? {
        guard let map = tiles[drawing], !map.isEmpty, let t = texture(for: drawing) else { return nil }
        let side = CGFloat(TileGrid.side)
        let area = map.keys.reduce(CGRect.null) { $0.union(CGRect(x: CGFloat($1.x) * side, y: CGFloat($1.y) * side, width: side, height: side)) }
        return paintBounds(of: t, near: area)
    }

    // MARK: Effects

    /// Everything a layer's finished look depends on.
    private struct StyleKey: Equatable {
        var axes: SIMD4<Float>, origin: SIMD4<Float>
        var looks: [Effect.Resolved]
        var travel: SIMD2<Double>
        /// Only set when the look changes by itself from frame to frame.
        var frame: Int?
        var revision: Int
    }
    /// Holding on to `source` keeps its address from being reused by a different picture.
    private struct Styled { var key: StyleKey; var source: MTLTexture; var texture: MTLTexture }
    private var styled: [UUID: Styled] = [:]
    private var finished: MTLTexture?

    private func styledTexture(_ doc: AnimDocument, _ layer: AnimLayer, _ frame: Int, _ source: MTLTexture, _ axes: SIMD4<Float>, _ origin: SIMD4<Float>,
                               _ commands: MTLCommandBuffer) -> MTLTexture? {
        let looks = (layer.effects ?? []).filter(\.isOn).map { $0.at(Double(frame)) }.filter { !$0.doesNothing }
        guard !looks.isEmpty else {
            if let old = styled.removeValue(forKey: layer.id) { pool.give(old.texture) }
            return nil
        }
        let moved = looks.contains { $0.kind == .motionBlur } ? doc.travel(layer, at: Double(frame)) : (x: 0, y: 0)
        let moves = looks.contains { [.grain, .noise, .wave, .wobble].contains($0.kind) }
        let key = StyleKey(axes: axes, origin: origin, looks: looks, travel: SIMD2(moved.x, moved.y), frame: moves ? frame : nil, revision: revision)
        let isLive = layer.id == liveLayer
        if !isLive, let s = styled[layer.id], s.key == key, s.source === source { return s.texture }

        guard let placed = pool.take(width, height) else { return nil }
        var u = LayerUniforms(axes: axes, origin: origin)
        compute(commands, effectPipelines.place, [source, placed]) { $0.setBytes(&u, length: MemoryLayout<LayerUniforms>.stride, index: 0) }
        let runner = EffectRunner(commands: commands, pool: pool, pipelines: effectPipelines, travel: key.travel, frame: frame, fps: doc.fps, isPicture: false)
        let result = runner.run(looks, on: placed)
        if result != nil { pool.give(placed) }
        let t = result ?? placed
        if let old = styled[layer.id] { pool.give(old.texture) }
        // A drawing in progress changes under the same key, so it must not be kept as an answer.
        styled[layer.id] = Styled(key: isLive ? StyleKey(axes: axes, origin: origin, looks: [], travel: .zero, frame: nil, revision: -1) : key, source: source, texture: t)
        return t
    }

    /// Adds whole-picture effects. Comes last, after the camera.
    func finish(_ t: MTLTexture, _ doc: AnimDocument, frame: Int, wait: Bool = false) -> MTLTexture {
        let looks = (doc.pictureEffects ?? []).filter { $0.isOn && !$0.kind.isForLayersOnly }.map { $0.at(Double(frame)) }.filter { !$0.doesNothing }
        guard !looks.isEmpty else { return t }
        if let finished { pool.give(finished) }
        finished = nil
        let moved = doc.cameraTravel(at: Double(frame))
        run(wait: wait) { commands in
            finished = EffectRunner(commands: commands, pool: pool, pipelines: effectPipelines, travel: SIMD2(moved.x, moved.y), frame: frame, fps: doc.fps, isPicture: true).run(looks, on: t)
        }
        return finished ?? t
    }

    /// Frames to ghost: neighboring drawings, or neighboring poses on a layer that is posed.
    private func onionFrames(_ doc: AnimDocument, _ layer: AnimLayer, _ frame: Int, _ onion: OnionSettings) -> (previous: [Int], next: [Int]) {
        let before = onion.showPrevious ? onion.previousCount : 0, after = onion.showNext ? onion.nextCount : 0
        if let rig = doc.rig(for: layer), rig.keys.count > 1 {
            if restingRig == rig.id { return ([], []) }
            let frames = rig.keys.map(\.frame)
            return (frames.filter { $0 < frame }.suffix(before).reversed(), Array(frames.filter { $0 > frame }.prefix(after)))
        }
        let near = layer.neighbors(of: frame, before: before, after: after)
        return (near.previous.map(\.start), near.next.map(\.start))
    }

    // MARK: Rigs

    /// A rig shown unbent while its bones are edited or its artwork is drawn on.
    private var restingRig: UUID?
    private enum SkinSource: Equatable { case tiles(TileMap), art(VectorArt) }
    private struct SkinKey: Hashable { var drawing: UUID; var layer: UUID }
    private struct CachedSkin {
        var source: SkinSource
        var bones: [Bone]
        var softness: Double
        var allowed: [UUID]?
        var dabs: [WeightDab]
        var skin: Skin
        var version: Int
    }
    private var skins: [SkinKey: CachedSkin] = [:]
    private var skinVersion = 0
    private struct BentKey: Hashable { var drawing: UUID; var version: Int; var moves: [Double] }
    private var bent: [BentKey: Cached] = [:]

    /// How a rig's bones hold one drawing. Worked out once and kept until something it depends on changes.
    func skin(_ rig: Rig, _ layer: AnimLayer, drawing: UUID, art: VectorArt?) -> (skin: Skin, version: Int)? {
        let source = art.map { SkinSource.art($0) } ?? .tiles(tiles[drawing] ?? [:])
        let key = SkinKey(drawing: drawing, layer: layer.id), dabs = layer.weights ?? []
        // Poses don't matter here, only the bones at rest.
        if var c = skins[key], c.source == source, c.bones == rig.bones, c.softness == rig.softness, c.allowed == layer.rigBones {
            if c.dabs != dabs {
                skinVersion += 1
                c.dabs = dabs
                c.skin.paint(dabs)
                c.version = skinVersion
                skins[key] = c
            }
            return (c.skin, c.version)
        }
        guard let cells = art.map({ Skin.Cells($0) }) ?? cells(of: drawing) else { return nil }
        if skins.count > 60 { skins.removeAll() }
        skinVersion += 1
        let made = Skin(cells: cells, rig: rig, allowed: layer.rigBones, dabs: dabs)
        skins[key] = CachedSkin(source: source, bones: rig.bones, softness: rig.softness, allowed: layer.rigBones, dabs: dabs, skin: made, version: skinVersion)
        return (made, skinVersion)
    }

    private func cells(of drawing: UUID) -> Skin.Cells? {
        guard let box = bounds(of: drawing), let t = texture(for: drawing) else { return nil }
        var g = Skin.Cells(box: box, size: Skin.Cells.size(for: box))
        let w = Int(box.width), h = Int(box.height)
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { t.getBytes($0.baseAddress!, bytesPerRow: w * 4, from: MTLRegionMake2D(Int(box.minX), Int(box.minY), w, h), mipmapLevel: 0) }
        for y in stride(from: 0, to: h, by: 2) {
            for x in stride(from: 0, to: w, by: 2) where px[(y * w + x) * 4 + 3] > 12 { g.fill(Double(box.minX) + Double(x), Double(box.minY) + Double(y)) }
        }
        return g
    }

    /// The pose to bend a layer into, or nil when it should be shown as drawn.
    private func bending(_ doc: AnimDocument, _ layer: AnimLayer, _ frame: Int) -> (rig: Rig, pose: RigPose)? {
        guard let rig = doc.rig(for: layer), !rig.bones.isEmpty, rig.id != restingRig else { return nil }
        let pose = rig.pose(at: Double(frame))
        return pose.isRest ? nil : (rig, pose)
    }

    private func bentTexture(_ source: MTLTexture, drawing: UUID, skin: Skin, version: Int, moves: [Affine]) -> MTLTexture? {
        useCounter += 1
        let key = BentKey(drawing: drawing, version: version, moves: moves.flatMap { [$0.a, $0.b, $0.c, $0.d, $0.tx, $0.ty] })
        if bent[key] != nil {
            bent[key]!.used = useCounter
            return bent[key]!.texture
        }
        while bent.count >= max(4, cacheCapacity / 4), let oldest = bent.min(by: { $0.value.used < $1.value.used })?.key { bent[oldest] = nil }
        let g = skin.cells, cw = g.columns + 1
        let to = skin.posed(moves)
        let points = to.enumerated().map { k, p -> SIMD4<Float> in
            let from = skin.corner(k)
            return SIMD4(Float(p.x), Float(p.y), Float(from.x), Float(from.y))
        }
        // Only squares with paint in or beside them, or the empty ones would smear across the picture.
        var index: [UInt32] = []
        for r in 0..<g.rows {
            for c in 0..<g.columns {
                let k = r * cw + c, four = [k, k + 1, k + cw, k + cw + 1]
                guard four.allSatisfy({ !skin.picks[$0].isEmpty }) else { continue }
                index += [four[0], four[1], four[2], four[1], four[3], four[2]].map(UInt32.init)
            }
        }
        guard !index.isEmpty, let t = Self.makeTexture(device, width, height, .rgba8Unorm),
              let pointBuffer = points.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }),
              let indexBuffer = index.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }) else { return nil }
        var canvas = SIMD4<Float>(Float(width), Float(height), 0, 0)
        let pass = MTLRenderPassDescriptor()
        clear(pass, t)
        run { commands in
            guard let e = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
            e.setRenderPipelineState(meshPipeline)
            e.setVertexBuffer(pointBuffer, offset: 0, index: 0)
            e.setVertexBytes(&canvas, length: 16, index: 1)
            e.setFragmentTexture(source, index: 0)
            e.drawIndexedPrimitives(type: .triangle, indexCount: index.count, indexType: .uint32, indexBuffer: indexBuffer, indexBufferOffset: 0)
            e.endEncoding()
        }
        bent[key] = Cached(texture: t, used: useCounter)
        return t
    }

    /// A layer's picture at a frame and how to place it on the page, or nil if there's nothing to show.
    private func drawn(_ doc: AnimDocument, _ layer: AnimLayer, _ frame: Int, _ space: CGAffineTransform,
                       isSkin: Bool = false) -> (texture: MTLTexture, axes: SIMD4<Float>, origin: SIMD4<Float>)? {
        let matrix = CGAffineTransform(doc.layerMatrix(layer, at: Double(frame))).concatenating(space)
        if layer.isVector {
            // Vector artwork is drawn in place, so it needs no further placing.
            guard let e = layer.exposure(at: frame), var art = doc.art(layer, at: frame), !art.shapes.isEmpty else { return nil }
            if let b = bending(doc, layer, frame), let s = skin(b.rig, layer, drawing: e.drawing, art: art) { art = s.skin.deform(art, s.skin.ordered(b.rig.transforms(b.pose))) }
            guard let t = vectorTexture(art, drawing: e.drawing, matrix: matrix) else { return nil }
            return (t, SIMD4(1, 0, 0, 1), SIMD4(0, 0, 0, 1))
        }
        guard let at = placement(matrix) else { return nil }
        if layer.id == liveLayer && !isSkin { return (live, at.axes, at.origin) }
        guard let drawing = layer.exposure(at: frame)?.drawing, let flat = texture(for: drawing) else { return nil }
        if let b = bending(doc, layer, frame), let s = skin(b.rig, layer, drawing: drawing, art: nil),
           let t = bentTexture(flat, drawing: drawing, skin: s.skin, version: s.version, moves: s.skin.ordered(b.rig.transforms(b.pose))) {
            return (t, at.axes, at.origin)
        }
        return (flat, at.axes, at.origin)
    }

    // MARK: Vector artwork

    private struct VectorKey: Hashable { var drawing: UUID; var m: [CGFloat] }
    private struct VectorCached { var art: VectorArt; var texture: MTLTexture; var used: Int }
    private var vectorCache: [VectorKey: [VectorCached]] = [:]
    private var vectorCount = 0

    private func vectorTexture(_ art: VectorArt, drawing: UUID, matrix m: CGAffineTransform) -> MTLTexture? {
        guard abs(m.a * m.d - m.b * m.c) > 1e-6 else { return nil }
        useCounter += 1
        let key = VectorKey(drawing: drawing, m: [m.a, m.b, m.c, m.d, m.tx, m.ty])
        if let i = vectorCache[key]?.firstIndex(where: { $0.art == art }) {
            vectorCache[key]![i].used = useCounter
            return vectorCache[key]![i].texture
        }
        if vectorCount >= max(4, cacheCapacity / 3) { dropOldVectors(keeping: max(2, cacheCapacity / 4)) }
        guard let t = rasterized(art, m) else { return nil }
        vectorCache[key, default: []].append(VectorCached(art: art, texture: t, used: useCounter))
        vectorCount += 1
        return t
    }

    private func dropOldVectors(keeping n: Int) {
        let uses = vectorCache.values.flatMap { $0.map(\.used) }.sorted(by: >)
        guard uses.count > n else { return }
        let limit = uses[n]
        vectorCache = vectorCache.compactMapValues { list in
            let kept = list.filter { $0.used > limit }
            return kept.isEmpty ? nil : kept
        }
        vectorCount = vectorCache.values.reduce(0) { $0 + $1.count }
    }

    private func rasterized(_ art: VectorArt, _ matrix: CGAffineTransform) -> MTLTexture? {
        guard let t = Self.makeTexture(device, width, height, .rgba8Unorm) else { return nil }
        for key in TileGrid.keys(in: canvasRect, width: width, height: height) { upload(nil, key, to: t) }
        if let p = VectorRaster.pixels(art, matrix: matrix, width: width, height: height) {
            p.data.withUnsafeBytes {
                t.replace(region: MTLRegionMake2D(Int(p.rect.minX), Int(p.rect.minY), Int(p.rect.width), Int(p.rect.height)), mipmapLevel: 0,
                          withBytes: $0.baseAddress!, bytesPerRow: Int(p.rect.width) * 4)
            }
        }
        return t
    }

    /// The shape being drawn right now, shown over its layer without redrawing the rest of it.
    private var vectorSketch: (layer: UUID, texture: MTLTexture)?

    func previewShape(_ shape: VShape?, layer: UUID, matrix: CGAffineTransform) {
        vectorSketch = shape.flatMap { rasterized(VectorArt(shapes: [$0]), matrix) }.map { (layer, $0) }
    }

    /// Turns vector artwork into painted pixels.
    func paintArt(_ art: VectorArt, into drawing: UUID) {
        var map: TileMap = [:]
        if let t = rasterized(art, .identity), let box = art.bounds {
            for key in TileGrid.keys(in: box.insetBy(dx: -2, dy: -2), width: width, height: height) { map[key] = download(key, from: t) }
        }
        setTiles(map, for: drawing)
    }

    /// All pixels of a finished composite, RGBA with premultiplied alpha.
    func pixels(_ doc: AnimDocument, frame: Int, background: Bool = true, space: CGAffineTransform = .identity, restingRig: UUID? = nil, effects: Bool = true) -> [UInt8] {
        let page = composite(doc, frame: frame, background: background, space: space, restingRig: restingRig, effects: effects, wait: true)
        return read(effects ? finish(page, doc, frame: frame, wait: true) : page)
    }

    func read(_ t: MTLTexture) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: t.width * t.height * 4)
        px.withUnsafeMutableBytes { t.getBytes($0.baseAddress!, bytesPerRow: t.width * 4, from: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0) }
        return px
    }

    /// The finished picture at `frame`, through the camera if there is one.
    func image(_ doc: AnimDocument, frame: Int, background: Bool = true) -> CGImage? {
        let page = throughCamera(composite(doc, frame: frame, background: background, wait: true), doc, frame: frame, wait: true)
        let t = finish(page, doc, frame: frame, wait: true)
        return PixelImage.make(Data(read(t)), width: t.width, height: t.height)
    }

    /// `transform` maps canvas pixels to screen pixels.
    func display(_ source: MTLTexture, in layer: CAMetalLayer, transform: CGAffineTransform, options: DisplayOptions) {
        guard let drawable = layer.nextDrawable() else { return }
        let m = transform.inverted()
        let scale = hypot(transform.a, transform.b)
        var u = DisplayUniforms(
            xAxis: SIMD4(Float(m.a), Float(m.b), 0, 0), yAxis: SIMD4(Float(m.c), Float(m.d), 0, 0), origin: SIMD4(Float(m.tx), Float(m.ty), 0, 0),
            canvas: SIMD4(Float(source.width), Float(source.height), Float(scale), Float(options.gridSpacing)),
            flags: SIMD4(options.transparent ? 1 : 0, Float(options.symmetry.rawValue), 0, 0),
            surround: SIMD4(0.075, 0.078, 0.086, 1))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        run { commands in
            guard let e = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
            e.setRenderPipelineState(displayPipeline)
            e.setFragmentBytes(&u, length: MemoryLayout<DisplayUniforms>.stride, index: 0)
            e.setFragmentTexture(source, index: 0)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            e.endEncoding()
            commands.present(drawable)
        }
    }

    // MARK: Metal helpers

    private func run(wait: Bool = false, _ body: (MTLCommandBuffer) -> Void) {
        guard let commands = queue.makeCommandBuffer() else { return }
        body(commands)
        commands.commit()
        if wait { commands.waitUntilCompleted() }
    }

    private func clear(_ pass: MTLRenderPassDescriptor, _ t: MTLTexture) {
        pass.colorAttachments[0].texture = t
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
    }

    private func keep(_ pass: MTLRenderPassDescriptor, _ t: MTLTexture) {
        pass.colorAttachments[0].texture = t
        pass.colorAttachments[0].loadAction = .load
        pass.colorAttachments[0].storeAction = .store
    }

    private func fill(_ target: MTLTexture, from source: MTLTexture?, _ commands: MTLCommandBuffer) {
        if let source {
            let e = commands.makeBlitCommandEncoder()
            e?.copy(from: source, to: target)
            e?.endEncoding()
        } else {
            let pass = MTLRenderPassDescriptor()
            clear(pass, target)
            commands.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
        }
    }

    private func compute(_ commands: MTLCommandBuffer, _ pipeline: MTLComputePipelineState, _ textures: [MTLTexture],
                         _ configure: (MTLComputeCommandEncoder) -> Void) {
        guard let e = commands.makeComputeCommandEncoder() else { return }
        e.setComputePipelineState(pipeline)
        for (i, t) in textures.enumerated() { e.setTexture(t, index: i) }
        configure(e)
        let w = pipeline.threadExecutionWidth
        let h = max(1, pipeline.maxTotalThreadsPerThreadgroup / w)
        e.dispatchThreadgroups(MTLSize(width: (width + w - 1) / w, height: (height + h - 1) / h, depth: 1),
                               threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        e.endEncoding()
    }
}

enum PixelImage {
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    static func make(_ rgba: Data, width: Int, height: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: rgba as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// A photo fitted to the middle of a see-through page.
    static func page(_ photo: Data, width: Int, height: Int) -> Data? {
        guard let source = CGImageSourceCreateWithData(photo as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        var out = Data(count: width * height * 4)
        let isDrawn = out.withUnsafeMutableBytes { p -> Bool in
            guard let c = CGContext(data: p.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            let k = min(Double(width) / Double(image.width), Double(height) / Double(image.height)), w = Double(image.width) * k, h = Double(image.height) * k
            c.interpolationQuality = .medium
            c.draw(image, in: CGRect(x: (Double(width) - w) / 2, y: (Double(height) - h) / 2, width: w, height: h))
            return true
        }
        return isDrawn ? out : nil
    }

    static func jpeg(_ image: CGImage, quality: Double) -> Data? {
        let out = NSMutableData()
        guard let d = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(d, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(d) ? out as Data : nil
    }

    /// A small picture of one drawing, made from its tiles without using the GPU.
    static func thumbnail(_ tiles: TileMap, width: Int, height: Int, maxSide: Int, codec: LZ4Codec) -> CGImage? {
        guard !tiles.isEmpty else { return nil }
        let step = max(1, max(width, height) / maxSide)
        let w = max(1, width / step), h = max(1, height / step)
        if let photo = tiles[.photo] { return page(photo, width: w, height: h).flatMap { make($0, width: w, height: h) } }
        var sum = [Int32](repeating: 0, count: w * h * 4)
        // Sample a few pixels per cell so thin lines still show.
        let stride = max(1, step / 4)
        for (key, packed) in tiles {
            let s = TileGrid.size(of: key, width: width, height: height)
            guard s.w > 0, s.h > 0, let raw = codec.unpack(packed, size: s.w * s.h * 4) else { continue }
            raw.withUnsafeBytes { p in
                for y in Swift.stride(from: 0, to: s.h, by: stride) {
                    let ty = (key.y * TileGrid.side + y) / step
                    guard ty < h else { continue }
                    for x in Swift.stride(from: 0, to: s.w, by: stride) {
                        let tx = (key.x * TileGrid.side + x) / step
                        guard tx < w else { continue }
                        let from = (y * s.w + x) * 4, to = (ty * w + tx) * 4
                        for c in 0..<4 { sum[to + c] += Int32(p[from + c]) }
                    }
                }
            }
        }
        let samples = Int32(max(1, (step / stride) * (step / stride)))
        var out = Data(count: w * h * 4)
        for i in 0..<w * h {
            // Boost faint coverage, scaling color by the same amount so hues hold.
            let total = sum[i * 4 + 3]
            guard total > 0 else { continue }
            let a = min(255, total * 2 / samples)
            for c in 0..<3 { out[i * 4 + c] = UInt8(min(a, Int32(Int(sum[i * 4 + c]) * Int(a) / Int(total)))) }
            out[i * 4 + 3] = UInt8(a)
        }
        return make(out, width: w, height: h)
    }
}
