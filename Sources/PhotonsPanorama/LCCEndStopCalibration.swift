import Foundation

/// End stops measured on the capture body used for the two CFV 100C lens profiles.
/// Coordinates here are always in the body's unrotated right/up millimetres.
public enum LCCEndStopCalibration: String, Codable {
    case cfv100cMax2026

    static let lens80ID = UUID(uuidString: "A060102A-B2E6-4408-A9C0-F151E042F87D")!

    static func legacyProfile(_ id: UUID, body: PanoramaCameraBody?) -> Self? {
        guard body == nil || body == .alpa12Max else { return nil }
        return id == LCCLensProfile.builtInID || id == lens80ID ? .cfv100cMax2026 : nil
    }

    // Means of the two independently zero-referenced measurements per stop (see Profiles/README.txt).
    var travel: PanoramaShiftRange { .init(left: 18.08, right: 18.16, up: 24.81, down: 18.35) }

    public func position(forReading reading: CGPoint, body: PanoramaCameraBody, orientation: PanoramaBodyOrientation) -> CGPoint {
        guard body == .alpa12Max else { return reading }
        var p = orientation.inverse.rotate(reading)
        switch p.x {
        case -18: p.x = -travel.left
        case 18: p.x = travel.right
        default: break
        }
        switch p.y {
        case -18: p.y = -travel.down
        case 25: p.y = travel.up
        default: break
        }
        return orientation.rotate(p)
    }
}

extension LCCLensProfile {
    /// Legacy files are migrated after integrity verification. Saving or sharing the result
    /// materializes physical positions, including for readers that ignore the optional provenance.
    mutating func resolveLegacyEndStops() {
        guard endStopCalibration == nil,
              let measured = LCCEndStopCalibration.legacyProfile(id, body: cameraBody) else { return }
        var changed = false
        for i in captures.indices {
            let p = measured.position(forReading: CGPoint(x: captures[i].shiftX, y: captures[i].shiftY),
                                      body: .alpa12Max, orientation: .degrees0)
            if p.x != captures[i].shiftX || p.y != captures[i].shiftY { changed = true }
            captures[i].shiftX = p.x
            captures[i].shiftY = p.y
        }
        if changed { endStopCalibration = measured }
    }
}
