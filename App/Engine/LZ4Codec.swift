import Foundation

/// The first byte says whether the tile was worth compressing.
struct LZ4Codec: TileCodec {
    let tag: UInt8 = 1

    func pack(_ raw: Data) -> Data? {
        if let small = try? (raw as NSData).compressed(using: .lz4) as Data, small.count < raw.count {
            return Data([1]) + small
        }
        return Data([0]) + raw
    }

    func unpack(_ packed: Data, size: Int) -> Data? {
        guard let kind = packed.first else { return nil }
        let body = packed.dropFirst()
        if kind == 0 { return body.count == size ? Data(body) : nil }
        guard let raw = try? (Data(body) as NSData).decompressed(using: .lz4) as Data, raw.count == size else { return nil }
        return raw
    }
}
