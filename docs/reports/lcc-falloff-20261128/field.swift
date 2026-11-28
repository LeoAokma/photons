import Foundation
import PhotonsPanorama

// Usage: field OUTPUT_DIRECTORY PROFILE...
// Export validated, losslessly decoded measurements and an independent prediction
// of the removed zero-shift flat from the same correction engine used by Photons.
let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let encoder = PropertyListEncoder()
encoder.outputFormat = .binary
for path in CommandLine.arguments.dropFirst(2) {
    var profile = try LCCProfileCodec.decode(Data(contentsOf: URL(fileURLWithPath: path)))
    let stem = profile.id.uuidString.lowercased()
    try encoder.encode(profile).write(to: out.appendingPathComponent(stem + ".plist"))
    guard profile.name.contains("43XL") else { continue }
    profile.captures.removeAll { $0.shiftX == 0 && $0.shiftY == 0 }
    let field = try LCCCorrectionField(profile: profile, orientation: .landscape)
    var rows = ["x,y,greenGain"]
    for y in -32...32 {
        for x in -43...43 {
            let point = CGPoint(x: Double(x)/2, y: Double(y)/2)
            if let gain = field.cameraGain(at: point) {
                rows.append("\(point.x),\(point.y),\(sqrt(gain.y * gain.w))")
            }
        }
    }
    try rows.joined(separator: "\n").write(to: out.appendingPathComponent(stem + ".csv"), atomically: true, encoding: .utf8)
}
