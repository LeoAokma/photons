import Foundation
import ImageIO
import PhotonsLocalization

/// Image compression for flattened RGB TIFFs (tag 259).
///
/// TIFF tag 259 spellings: 1 = none, 5 = LZW, 7 = JPEG, 8 = Adobe Deflate (ZIP).
/// `.zip` is the default so ordinary TIFF exports shrink without a visible pixel change.
public enum TIFFCompression: String, Codable, CaseIterable, Sendable {
    case zip, lzw, uncompressed = "none", jpeg

    public var displayName: String {
        switch self {
        case .zip: return "ZIP"
        case .lzw: return "LZW"
        case .uncompressed: return Loc.t("不压缩")
        case .jpeg: return "JPEG"
        }
    }

    /// TIFF tag 259 value for this choice.
    public var tag: Int {
        switch self {
        case .uncompressed: return 1
        case .lzw: return 5
        case .jpeg: return 7
        case .zip: return 8
        }
    }

    /// 8-bit and long edge ≤ 30000 can use JPEG (tag 7); everything else [.zip, .lzw, .uncompressed].
    public static func choices(bitDepth: Int, longEdge: Int) -> [Self] {
        bitDepth == 8 && longEdge <= 30_000 ? allCases : [.zip, .lzw, .uncompressed]
    }

    /// Writes tag 259 into `properties[kCGImagePropertyTIFFDictionary]` (1/5/7/8) and, for .jpeg,
    /// sets `kCGImageDestinationLossyCompressionQuality` from `quality`.
    /// Disallowed choice → throws `TIFFCompressionError.jpegNeeds8Bit`.
    public func apply(to properties: inout [CFString: Any], bitDepth: Int, longEdge: Int,
                      quality: Double) throws {
        guard Self.choices(bitDepth: bitDepth, longEdge: longEdge).contains(self) else {
            throw TIFFCompressionError.jpegNeeds8Bit
        }
        // Keep every existing TIFF key (camera make/model, resolution, …); only tag 259 changes.
        var tiff: [String: Any] = [:]
        if let existing = properties[kCGImagePropertyTIFFDictionary] as? NSDictionary {
            for (key, value) in existing {
                if let key = key as? String {
                    tiff[key] = value
                } else if let key = key as? NSString {
                    tiff[key as String] = value
                }
            }
        }
        tiff[kCGImagePropertyTIFFCompression as String] = tag
        properties[kCGImagePropertyTIFFDictionary] = tiff
        // Only JPEG is lossy; the other three choices must not write a quality key and stay
        // byte-identical to the previous lossless writer behaviour.
        if self == .jpeg {
            properties[kCGImageDestinationLossyCompressionQuality] = quality
        }
    }
}

/// Error thrown when TIFF compression is not legal for the output being written.
public struct TIFFCompressionError: LocalizedError, Equatable, Sendable {
    public enum Kind: Sendable, Equatable {
        case jpegNeeds8Bit
    }

    public let kind: Kind

    public init(kind: Kind) {
        self.kind = kind
    }

    public static let jpegNeeds8Bit = TIFFCompressionError(kind: .jpegNeeds8Bit)

    public var errorDescription: String? {
        switch kind {
        case .jpegNeeds8Bit:
            return Loc.t("JPEG 压缩仅支持 8 位、长边不超过 30000 像素")
        }
    }
}
