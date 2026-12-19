import Foundation
import Compression

/// Compact XMP values keep real panorama seam masks below ImageIO's metadata limits.
/// The uncompressed payload is still the portable JSON manifest; old base64 JSON remains readable.
public enum PanoramaMetadataPacket {
    private static let maxBytes = 32 * 1024 * 1024

    public static func string(_ data: Data) -> String {
        guard !data.isEmpty, data.count <= maxBytes else { return data.base64EncodedString() }
        let capacity = data.count + 1024
        var compressed = Data(count: capacity)
        let capacityValue = capacity
        let encoded = compressed.withUnsafeMutableBytes { dst -> Int in
            data.withUnsafeBytes { src -> Int in
                guard let dstBase = dst.bindMemory(to: UInt8.self).baseAddress,
                      let srcBase = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(dstBase, capacityValue, srcBase, data.count,
                                                 nil, COMPRESSION_ZLIB)
            }
        }
        guard encoded > 0, encoded < data.count else { return data.base64EncodedString() }
        compressed.count = encoded
        // COMPRESSION_ZLIB emits a raw DEFLATE stream, without a zlib wrapper.
        return "deflate:\(data.count):\(compressed.base64EncodedString())"
    }

    public static func data(_ value: String) -> Data? {
        guard value.utf8.count <= maxBytes else { return nil }
        guard value.hasPrefix("deflate:") else { return Data(base64Encoded: value) }
        let fields = value.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard fields.count == 3, fields[0] == "deflate",
              let size = Int(fields[1]), size > 0, size <= maxBytes,
              let input = Data(base64Encoded: String(fields[2])), !input.isEmpty else { return nil }
        // One spare byte distinguishes exactly sized output from truncated output or a bomb.
        let outputCapacity = size + 1
        var output = Data(count: outputCapacity)
        let decoded = output.withUnsafeMutableBytes { dst -> Int in
            input.withUnsafeBytes { src -> Int in
                guard let dstBase = dst.bindMemory(to: UInt8.self).baseAddress,
                      let srcBase = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(dstBase, outputCapacity, srcBase, input.count,
                                                 nil, COMPRESSION_ZLIB)
            }
        }
        guard decoded == size else { return nil }
        output.count = decoded
        return output
    }
}
