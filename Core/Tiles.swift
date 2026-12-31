#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

struct TileKey: Hashable, Codable {
    var x: Int
    var y: Int
}

/// Packs one tile's pixels. The app uses LZ4; tests use the plain version here.
protocol TileCodec {
    var tag: UInt8 { get }
    func pack(_ raw: Data) -> Data?
    func unpack(_ packed: Data, size: Int) -> Data?
}

struct RawCodec: TileCodec {
    let tag: UInt8 = 0
    func pack(_ raw: Data) -> Data? { raw }
    func unpack(_ packed: Data, size: Int) -> Data? { packed.count == size ? packed : nil }
}

typealias TileMap = [TileKey: Data]

extension TileKey {
    /// Holds a whole compressed photo instead of a tile. Frames of a video are kept this way, at a fraction of the size.
    static let photo = TileKey(x: 1 << 20, y: 0)
}

/// Pixels are stored in 256-pixel tiles. Empty tiles take no space, copies share
/// memory, and undo keeps only the tiles a stroke touched.
enum TileGrid {
    static let side = 256

    static func keys(in rect: CGRect, width: Int, height: Int) -> [TileKey] {
        let r = rect.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !r.isNull, r.width > 0, r.height > 0 else { return [] }
        let x0 = Int(r.minX) / side, x1 = (Int(r.maxX.rounded(.up)) - 1) / side
        let y0 = Int(r.minY) / side, y1 = (Int(r.maxY.rounded(.up)) - 1) / side
        return (y0...max(y0, y1)).flatMap { y in (x0...max(x0, x1)).map { TileKey(x: $0, y: y) } }
    }

    /// Pixel size of a tile; tiles on the right and bottom edges can be smaller.
    static func size(of key: TileKey, width: Int, height: Int) -> (w: Int, h: Int) {
        (min(side, width - key.x * side), min(side, height - key.y * side))
    }
}

struct PixelPatch {
    var drawing: UUID
    var before: [TileKey: Data?]
    var after: [TileKey: Data?]
}

/// One undoable action: a document change, a pixel change, or both.
struct UndoStep {
    var name: String
    var documentBefore: AnimDocument
    var documentAfter: AnimDocument
    var patches: [PixelPatch] = []

    var cost: Int {
        2_000 + patches.reduce(0) { sum, p in
            sum + p.before.values.reduce(0) { $0 + ($1?.count ?? 0) } + p.after.values.reduce(0) { $0 + ($1?.count ?? 0) }
        }
    }
}

/// Undo history bounded by memory rather than by a step count.
struct History {
    private(set) var undoStack: [UndoStep] = []
    private(set) var redoStack: [UndoStep] = []
    private(set) var bytes = 0
    var limit = 200_000_000

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    mutating func push(_ step: UndoStep) {
        bytes -= redoStack.reduce(0) { $0 + $1.cost }
        redoStack.removeAll()
        undoStack.append(step)
        bytes += step.cost
        while bytes > limit, undoStack.count > 1 { bytes -= undoStack.removeFirst().cost }
    }

    mutating func undo() -> UndoStep? {
        guard let s = undoStack.popLast() else { return nil }
        redoStack.append(s)
        return s
    }

    mutating func redo() -> UndoStep? {
        guard let s = redoStack.popLast() else { return nil }
        undoStack.append(s)
        return s
    }
}

/// On-disk form of one drawing.
enum CelFile {
    private static let magic = Array("ANMC".utf8)

    static func encode(_ tiles: TileMap, codecTag: UInt8) -> Data {
        var d = Data(magic)
        d.append(contentsOf: [1, codecTag])
        append(UInt32(tiles.count), to: &d)
        for (k, v) in tiles.sorted(by: { ($0.key.y, $0.key.x) < ($1.key.y, $1.key.x) }) {
            append(UInt32(k.x), to: &d)
            append(UInt32(k.y), to: &d)
            append(UInt32(v.count), to: &d)
            d.append(v)
        }
        return d
    }

    /// Returns nil for a damaged file rather than guessing at its contents.
    static func decode(_ data: Data, codecTag: UInt8) -> TileMap? {
        let d = Data(data) // rebase indices to zero
        guard d.count >= 10, Array(d[0..<4]) == magic, d[4] == 1, d[5] == codecTag else { return nil }
        var at = 6
        func u32() -> Int? {
            guard at + 4 <= d.count else { return nil }
            defer { at += 4 }
            return Int(d[at]) | Int(d[at + 1]) << 8 | Int(d[at + 2]) << 16 | Int(d[at + 3]) << 24
        }
        guard let count = u32() else { return nil }
        var tiles: TileMap = [:]
        for _ in 0..<count {
            guard let x = u32(), let y = u32(), let n = u32(), at + n <= d.count else { return nil }
            tiles[TileKey(x: x, y: y)] = d.subdata(in: at..<at + n)
            at += n
        }
        return at == d.count ? tiles : nil
    }

    private static func append(_ v: UInt32, to d: inout Data) {
        d.append(contentsOf: [UInt8(v & 255), UInt8(v >> 8 & 255), UInt8(v >> 16 & 255), UInt8(v >> 24 & 255)])
    }
}
