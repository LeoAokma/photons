import Foundation
import ImageIO

/// An explicit output type survives loss of the heavier stitching manifest.
public enum PhotonsPanoramaLabel {
    public static let comment = "Photons Panorama"
    static let namespace = "https://photons.app/ns/panorama/1.0/"
    static let prefix = "photonsPano"
    static let path = "photonsPano:ImageType"

    public static func includesLabel(_ text: String?) -> Bool {
        text?.components(separatedBy:.newlines).contains { $0.trimmingCharacters(in:.whitespaces) == comment } == true
    }

    public static func appending(to existing: String?) -> String {
        guard let existing,!existing.isEmpty else { return comment }
        return includesLabel(existing) ? existing : existing + "\n" + comment
    }

    public static func isMarked(_ metadata: CGImageMetadata?) -> Bool {
        guard let metadata else { return false }
        return CGImageMetadataCopyStringValueWithPath(metadata,nil,path as CFString) as String? == "Panorama"
    }

    public static func mark(_ metadata: CGMutableImageMetadata, existingComment: String? = nil) {
        CGImageMetadataRegisterNamespaceForPrefix(metadata,namespace as CFString,prefix as CFString,nil)
        CGImageMetadataSetValueWithPath(metadata,nil,path as CFString,"Panorama" as CFString)
        CGImageMetadataSetValueMatchingImageProperty(metadata,kCGImagePropertyExifDictionary,kCGImagePropertyExifUserComment,
                                                     appending(to:existingComment) as CFString)
    }

    /// Skip decoding seam masks while encoding a second container for an existing JSON manifest.
    public static func isComposite(packet: Data) -> Bool {
        struct Frame: Decodable { let nativeFootprintMM: CGSize? }
        struct Geometry: Decodable { let frames: [Frame] }
        guard let geometry=try? JSONDecoder().decode(Geometry.self,from:packet) else {return false}
        return geometry.frames.count > 1 || geometry.frames.first?.nativeFootprintMM != nil
    }
}

public extension PanoramaManifest {
    var isComposite: Bool { frames.count > 1 || frames.first?.nativeFootprintMM != nil }
}
