import Foundation
import GRDB
import PhotonsLocalization

/// A photographer's readings for one library asset. Nil means unknown, including on a single axis.
public struct CaptureAnnotation: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "capture_annotations"
    public let assetID: String
    public var bodyID: String?
    public var bodyName: String?
    public var lensID: String?
    public var lensName: String?
    public var shiftXMM: Double?
    public var shiftYMM: Double?
    public var shiftXSolved: Bool?
    public var shiftYSolved: Bool?
    public var tiltDegrees: Double?
    public var swingDegrees: Double?

    public init(assetID: String) { self.assetID = assetID }
    enum CodingKeys: String, CodingKey {
        case assetID = "asset_id", bodyID = "body_id", bodyName = "body_name"
        case lensID = "lens_id", lensName = "lens_name"
        case shiftXMM = "shift_x_mm", shiftYMM = "shift_y_mm"
        case shiftXSolved = "shift_x_solved", shiftYSolved = "shift_y_solved"
        case tiltDegrees = "tilt_deg", swingDegrees = "swing_deg"
    }
}

public extension Catalog {
    func captureAnnotation(for assetID: String) throws -> CaptureAnnotation {
        try dbQueue.read { db in
            try CaptureAnnotation.fetchOne(db, key: assetID) ?? CaptureAnnotation(assetID: assetID)
        }
    }

    func captureAnnotations(for assetIDs: [String]) throws -> [CaptureAnnotation] {
        try dbQueue.read { db in
            var records: [String:CaptureAnnotation] = [:]
            for start in stride(from:0,to:assetIDs.count,by:400) {
                let chunk=Array(assetIDs[start..<min(start+400,assetIDs.count)])
                for record in try CaptureAnnotation.filter(keys:chunk).fetchAll(db) {
                    records[record.assetID]=record
                }
            }
            return assetIDs.map {records[$0] ?? CaptureAnnotation(assetID:$0)}
        }
    }

    /// Read just the cached identity flag, without loading the potentially large EXIF/XMP blobs.
    func panoramaIDs(in assetIDs: [String]) throws -> Set<String> {
        try dbQueue.read { db in
            var result = Set<String>()
            for start in stride(from:0,to:assetIDs.count,by:400) {
                let chunk=Array(assetIDs[start..<min(start+400,assetIDs.count)])
                let request=AssetMetadata.filter(keys:chunk).filter(Column("is_photons_panorama") == true).select(Column("asset_id"))
                result.formUnion(try String.fetchAll(db,request))
            }
            return result
        }
    }

    /// Compare in the same transaction as the write so two windows cannot silently overwrite a draft.
    func saveCaptureAnnotation(_ draft: CaptureAnnotation, replacing original: CaptureAnnotation) throws {
        try saveCaptureAnnotations([.init(original:original, value:draft)])
    }

    /// Either every named photo is updated or the transaction rolls back.
    func saveCaptureAnnotations(_ changes: [CaptureAnnotationChange]) throws {
        try dbQueue.write { db in
            for change in changes {
                let draft=change.value, original=change.original
                guard draft.assetID == original.assetID,
                      (draft.bodyID == nil) == (draft.bodyName == nil),
                      (draft.lensID == nil) == (draft.lensName == nil),
                      [draft.shiftXMM,draft.shiftYMM,draft.tiltDegrees,draft.swingDegrees].compactMap({$0}).allSatisfy(\.isFinite)
                else { throw CatalogError.fileOperationFailed(L10n.tr("captureAnnotation.invalid")) }
                let empty = CaptureAnnotation(assetID:draft.assetID)
                let current = try CaptureAnnotation.fetchOne(db,key:draft.assetID) ?? empty
                guard current != draft else {continue}
                guard current == original else {throw CatalogError.fileOperationFailed(L10n.tr("captureAnnotation.conflict"))}
                if draft.shiftXMM != current.shiftXMM || draft.shiftYMM != current.shiftYMM ||
                    draft.shiftXSolved != current.shiftXSolved || draft.shiftYSolved != current.shiftYSolved {
                    let panorama = try Bool.fetchOne(db,sql:"SELECT is_photons_panorama FROM asset_metadata WHERE asset_id=?",arguments:[draft.assetID])
                    if panorama == true {throw CatalogError.fileOperationFailed(L10n.tr("captureAnnotation.panorama"))}
                }
                if draft == empty { _ = try CaptureAnnotation.deleteOne(db,key:draft.assetID) }
                else { try draft.save(db) }
            }
        }
    }

    /// Refuse ambiguous copies when resolving frames of an older embedded stitch by path.
    func captureAssetID(at url: URL) throws -> String? {
        let candidates = try dbQueue.read { db in
            try Asset.fetchAll(db,sql:"SELECT * FROM assets WHERE deleted=0 AND filename=? COLLATE NOCASE",arguments:[url.lastPathComponent])
        }
        let matches=try candidates.filter {try fileURL(for:$0).standardizedFileURL == url.standardizedFileURL}
        return matches.count == 1 ? matches[0].id : nil
    }
}

public struct CaptureAnnotationChange: Sendable {
    public let original: CaptureAnnotation
    public let value: CaptureAnnotation
    public init(original: CaptureAnnotation,value: CaptureAnnotation) {self.original=original;self.value=value}
}
