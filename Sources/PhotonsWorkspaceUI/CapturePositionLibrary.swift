import Foundation
import PhotonsCatalog
import PhotonsPanorama

/// Bind tool inputs to their original library asset IDs, independent of the current selection.
public struct CapturePositionLibrary {
    public let catalog: Catalog
    public let assetIDs: [URL: String]
    public init(catalog: Catalog, sources: [(URL, String)]) {
        self.catalog = catalog
        assetIDs = Dictionary(sources.map { ($0.0.standardizedFileURL, $0.1) }, uniquingKeysWith: { first, _ in first })
    }

    public func annotation(_ url: URL) throws -> CaptureAnnotation? {
        guard let id = try assetIDs[url.standardizedFileURL] ?? catalog.captureAssetID(at:url) else { return nil }
        return try catalog.captureAnnotation(for: id)
    }
    public func equipment(for urls: [URL]) throws -> (body: PanoramaCameraBody?, lens: UUID?) {
        let records = try urls.compactMap(annotation)
        let bodies = Set(records.compactMap(\.bodyID)), lenses = Set(records.compactMap(\.lensID))
        let body = bodies.count == 1 ? CameraBodyStore().catalog().bodies.first { $0.id == bodies.first } : nil
        return (body, lenses.count == 1 ? lenses.first.flatMap(UUID.init(uuidString:)) : nil)
    }
    public func hints(for urls: [URL]) throws -> [Int: PanoramaShiftHint] {
        var hints: [Int: PanoramaShiftHint] = [:]
        for (index, url) in urls.enumerated() {
            if let position = try annotation(url)?.shiftReading {
                hints[index] = .init(x: position.x.map(PanoramaAxisHint.millimeters) ?? .unknown,
                                     y: position.y.map(PanoramaAxisHint.millimeters) ?? .unknown)
            }
        }
        return hints
    }
}

public extension CaptureAnnotation {
    var shiftReading: PanoramaShiftPosition? {
        guard shiftXMM != nil || shiftYMM != nil else { return nil }
        return .init(x: shiftXMM, y: shiftYMM)
    }
}
