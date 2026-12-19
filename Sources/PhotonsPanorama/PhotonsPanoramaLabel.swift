import Foundation
import ImageIO

/// An explicit output type that survives loss of the heavier stitching manifest.
public enum PhotonsPanoramaLabel {
    public static let comment = "Photons Panorama"
    public static let namespace = "https://photons.app/ns/panorama/1.0/"
    public static let prefix = "photonsPano"
    public static let path = "photonsPano:ImageType"
    public static let value = "Panorama"

    /// True when an EXIF UserComment already carries the `Photons Panorama` line.
    public static func includesLabel(_ text: String?) -> Bool {
        guard let text else { return false }
        return text.components(separatedBy: .newlines).contains { line in
            line.trimmingCharacters(in: CharacterSet(charactersIn: "\0")) == comment
        }
    }

    /// Appends the line once (newline-joined); `nil`/empty → just the line.
    public static func appending(to existing: String?) -> String {
        if let existing {
            if includesLabel(existing) { return existing }
            if !existing.isEmpty { return existing + "\n" + comment }
        }
        return comment
    }

    /// True when the XMP metadata has `photonsPano:ImageType == "Panorama"`.
    public static func isMarked(_ metadata: CGImageMetadata?) -> Bool {
        guard let metadata,
              let value = CGImageMetadataCopyStringValueWithPath(metadata, nil, path as CFString) as String?
        else { return false }
        return value == self.value
    }

    /// Registers the namespace and sets `photonsPano:ImageType = Panorama` + the EXIF UserComment line
    /// (via `kCGImagePropertyExifDictionary`/`kCGImagePropertyExifUserComment`).
    public static func mark(_ metadata: CGMutableImageMetadata, existingComment: String? = nil) {
        _ = CGImageMetadataRegisterNamespaceForPrefix(metadata, namespace as CFString,
                                                       prefix as CFString, nil)
        _ = CGImageMetadataSetValueWithPath(metadata, nil, path as CFString, value as CFString)
        let merged = appending(to: existingComment)
        _ = CGImageMetadataSetValueMatchingImageProperty(
            metadata,
            kCGImagePropertyExifDictionary as CFString,
            kCGImagePropertyExifUserComment as CFString,
            merged as CFString)
    }
}
