import Foundation
import PhotonsCatalog
import PhotonsLocalization

/// 648 — errors for session-level named saved filters (643).
public enum SavedFilterSessionError: LocalizedError, Equatable {
    case noLibrary

    public var errorDescription: String? {
        switch self {
        case .noLibrary: return Loc.t("未打开库")
        }
    }
}
