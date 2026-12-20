#if os(iOS)
import Foundation
import UniformTypeIdentifiers
import PhotonsCatalog
import PhotonsFileAccess

/// Keep the provider's file bytes (including RAW and EXIF) instead of asking for a UIImage.
struct MobilePhotoDrop {
    // Some file providers advertise only a filename-based IIQ type.
    private static let iiq = UTType(filenameExtension: "iiq")
    static let photoTypes: [UTType] = [.image, .rawImage] + [iiq].compactMap { $0 }

    private let provider: NSItemProvider
    private let representation: UTType

    init?(_ provider: NSItemProvider) {
        let offered = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        let images = offered.filter { $0.conforms(to: .image) }
        guard let type = offered.first(where: { $0 == Self.iiq })
            ?? images.first(where: { $0.conforms(to: .rawImage) })
            ?? images.first(where: { AssetKind.detect($0.preferredFilenameExtension ?? "") != nil })
            ?? images.first
            ?? (provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) ? .fileURL : nil)
        else { return nil }
        self.provider = provider
        representation = type
    }

    func stage(in directory: URL) async throws -> URL {
        let suggested = provider.suggestedName
        let type = representation
        return try await withCheckedThrowingContinuation { continuation in
            // The temporary representation expires as soon as this callback returns.
            let receive: @Sendable (URL?, Error?) -> Void = { source, error in
                do {
                    guard let source, source.isFileURL else { throw error ?? CocoaError(.fileReadUnknown) }
                    let access = FileAccess(source)
                    defer { withExtendedLifetime(access) {} }
                    guard try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                        throw CocoaError(.fileReadUnsupportedScheme)
                    }
                    let ext = AssetKind.detect(source.pathExtension) != nil
                        ? source.pathExtension : type.preferredFilenameExtension ?? ""
                    guard AssetKind.detect(ext) != nil else { throw CocoaError(.fileReadCorruptFile) }
                    // Never interpret suggested names as paths. Isolating each item also allows
                    // two different providers to offer photos with the same file name.
                    let name = (suggested as NSString?)?.lastPathComponent ?? source.lastPathComponent
                    let stem = (name as NSString).deletingPathExtension
                    // Suggested names can describe the camera original, e.g. a CR3 exported
                    // as DNG. Keep the delivered representation's extension for decoder routing.
                    let safeStem = stem.isEmpty || stem == "." || stem == ".." ? "Photo" : stem
                    let destination = directory.appendingPathComponent(safeStem).appendingPathExtension(ext)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: source, to: destination)
                    continuation.resume(returning: destination)
                } catch { continuation.resume(throwing: error) }
            }
            if type == .fileURL {
                _ = provider.loadObject(ofClass: URL.self) { url, error in receive(url, error) }
            } else {
                provider.loadFileRepresentation(forTypeIdentifier: type.identifier, completionHandler: receive)
            }
        }
    }
}
#endif
