import Foundation
import PhotonsLocalization

/// A decision for one calibration and one set of input files. It is never saved in a profile or export.
public struct LCCBackConfirmation: Equatable, Sendable {
    public let profileID: UUID
    public let calibrationCamera: String
    public let targetCameras: [String]
    public let sources: [URL]
    private let targetKeys: Set<String>

    public init?(profile: LCCProfileSummary, cameras: [String], sources: [URL]) {
        let calibration = LCCProfileSummary.cameraKey(profile.camera)
        let different = cameras.filter { LCCProfileSummary.cameraKey($0) != calibration }
        guard !different.isEmpty else { return nil }
        profileID = profile.id
        calibrationCamera = profile.camera
        targetCameras = Array(Set(different)).sorted()
        targetKeys = Set(different.map(LCCProfileSummary.cameraKey))
        self.sources = sources
    }

    public var message: String {
        L10n.tr("lcc.back.warning", calibrationCamera, targetCameras.joined(separator: ", "))
    }

    func permits(_ profile: LCCProfileSummary, camera: String) -> Bool {
        profile.id == profileID && LCCProfileSummary.cameraKey(profile.camera) == LCCProfileSummary.cameraKey(calibrationCamera)
            && targetKeys.contains(LCCProfileSummary.cameraKey(camera))
    }
}

extension LCCLensProfile {
    public func withBackConfirmation(_ confirmation: LCCBackConfirmation?) -> Self {
        var copy = self
        copy.backConfirmation = confirmation
        return copy
    }
}
