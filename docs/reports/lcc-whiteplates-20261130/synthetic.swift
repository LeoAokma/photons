import CoreGraphics
import Foundation
import PhotonsExtensions
import PhotonsPanorama

// Run from the repository root. Arguments: a CFV 100C 3FR for camera metadata,
// and optionally a bundled lens stem. The template contributes no image samples.
let templateURL = URL(fileURLWithPath: CommandLine.arguments[1])
let width = 512, height = 384
let camera = try CameraMosaic(url: templateURL, visibleWidth: width, visibleHeight: height)
let store = LCCProfileStore()
let lenses = ["43xl-2i", "60xl-2i", "80n", "105-apo-sironar-digital", "120aa", "120n"]
let positions = [CGPoint.zero, CGPoint(x: -12.7, y: -9.3), CGPoint(x: 13.4, y: -11.8),
                 CGPoint(x: -9.1, y: 16.7), CGPoint(x: 12.3, y: 14.1)]
enum Scene: String, CaseIterable {
    case flat, checker, brightLeft, brightRight, skyAndGround

    func signal(u: Double, v: Double) -> SIMD3<Double> {
        switch self {
        case .flat:
            return SIMD3(repeating: 0.29)
        case .checker:
            let tile = (Int(u * 8) + Int(v * 6)) % 2 == 0 ? 0.19 : 0.41
            return SIMD3(repeating: tile + 0.015 * sin(30 * .pi * u) * cos(16 * .pi * v))
        case .brightLeft, .brightRight:
            let axis = self == .brightRight ? u - 0.5 : 0.5 - u
            return SIMD3(repeating: 0.29 * exp2(1.5 * axis))
        case .skyAndGround:
            let horizon = 0.50 + 0.08 * sin(2 * .pi * u) + 0.03 * cos(5 * .pi * u)
            if v < horizon {
                let haze = v / horizon
                return SIMD3(0.14 + 0.18 * haze, 0.26 + 0.15 * haze, 0.50 + 0.06 * haze)
            }
            let t = 0.20 + 0.09 * u + 0.035 * sin(10 * .pi * u) * cos(8 * .pi * v)
            return SIMD3(t * 0.71, t * 1.12, t * 0.65)
        }
    }
}

struct Row: Encodable {
    let lens: String, scene: String
    let h: Double, v: Double
    var estimatedH: Double?, estimatedV: Double?, coverage: Double?, dngBytes: Int?
    var rawEV: Double?, correctedEV: Double?, oracleEV: Double?
    var failure: String?
}

func point(u: Double, v: Double, shift: CGPoint) -> CGPoint {
    CGPoint(x: (u - 0.5) * 43.8 + shift.x, y: (0.5 - v) * 32.9 + shift.y)
}

func samples(scene: Scene, position: CGPoint, field: LCCCorrectionField) -> [Float] {
    var values = [Float](repeating: 0, count: width * height)
    let neutral = camera.neutral
    let response = SIMD4(neutral[0], neutral[1], neutral[2], neutral[1])
    for y in 0..<height {
        for x in 0..<width {
            let u = (Double(x) + 0.5) / Double(width), v = (Double(y) + 0.5) / Double(height)
            let c = scene.signal(u: u, v: v)
            let clean = SIMD4(c.x, c.y, c.z, c.y) * response
            guard let gain = field.cameraGain(at: point(u: u, v: v, shift: position)) else {
                preconditionFailure("Synthetic truth outside measured field")
            }
            let site = camera.pattern[(y % 2) * 2 + x % 2]
            let observed = clean[site] / gain[site]
            precondition(observed.isFinite && observed > 0 && observed < 1)
            values[y * width + x] = Float(observed)
        }
    }
    return values
}

// Spatial RMS in green EV after removing a global exposure difference. Reapply
// the estimated profile to quantized sensor values, compared to the clean scene.
// The oracle uses the generating position as an independent sign/round-trip check.
func errors(scene: Scene, observed: [Float], field: LCCCorrectionField,
            truth: CGPoint, estimated: CGPoint, scale: Double) -> SIMD3<Double> {
    var sum = SIMD3<Double>.zero, squared = sum, count = 0.0
    let green = camera.pattern.firstIndex(of: 1)!
    for y in stride(from: green / 2, to: height, by: 8) {
        for x in stride(from: green % 2, to: width, by: 8) {
            let u = (Double(x) + 0.5) / Double(width), v = (Double(y) + 0.5) / Double(height)
            let clean = scene.signal(u: u, v: v).y * camera.neutral[1]
            let q = point(u: u, v: v, shift: estimated)
            let estimateGain = field.cameraGain(at: CGPoint(x: q.x / scale, y: q.y / scale))?.y ?? 1
            let truthGain = field.cameraGain(at: point(u: u, v: v, shift: truth))!.y
            let ratio = Double(observed[width * y + x]) / clean
            let e = SIMD3(log2(ratio), log2(ratio * estimateGain), log2(ratio * truthGain))
            sum += e
            squared += e * e
            count += 1
        }
    }
    let variance = squared / count - (sum / count) * (sum / count)
    return SIMD3(sqrt(max(0, variance.x)), sqrt(max(0, variance.y)), sqrt(max(0, variance.z)))
}

func evaluate(lens: String, profile: LCCLensProfile, field: LCCCorrectionField,
              scene: Scene, shift: CGPoint, directory: URL) -> Row {
    var row = Row(lens: lens, scene: scene.rawValue, h: shift.x, v: shift.y)
    let url = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("dng")
    do {
        let dng = camera.dng(samples: samples(scene: scene, position: shift, field: field),
                             neutral: camera.neutral)
        precondition(dng.exposure == 0)
        defer { if FileManager.default.fileExists(atPath: url.path) { try! FileManager.default.removeItem(at: url) } }
        try dng.data.write(to: url)
        row.dngBytes = dng.data.count
        let input = try PanoramaSource(url: url)
        precondition(input.size == CGSize(width: width, height: height) && input.orientation == 1 &&
                     input.sensor?.width == 43.8 && input.sensor?.height == 32.9 && input.isRAW && !input.suggestsNativePanorama)
        let result = try LCCCorrectionEngine.single(scene: input, profile: profile, position: nil, refine: true,
                                                    reading: nil, body: .alpa12XY, orientation: .degrees0)
        try LCCCorrectionEngine.validatePreview(result.plan)
        row.estimatedH = result.position.x
        row.estimatedV = result.position.y
        row.coverage = result.plan.lccState?.coveredFraction
        let decoded = try CameraMosaic(url: url, visibleWidth: width, visibleHeight: height)
        let rms = errors(scene: scene, observed: decoded.samples, field: field, truth: shift, estimated: result.position,
                         scale: result.plan.lccState?.profileScale ?? 1)
        row.rawEV = rms.x; row.correctedEV = rms.y; row.oracleEV = rms.z
    } catch { row.failure = error.localizedDescription }
    return row
}

func run() throws {
    let fm = FileManager.default
    let directory = fm.temporaryDirectory.appendingPathComponent("photons-synth-" + UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try! fm.removeItem(at: directory) }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    for lens in lenses where CommandLine.arguments.count < 3 || lens == CommandLine.arguments[2] {
        let bundleURL = URL(fileURLWithPath: "Sources/PhotonsPanorama/Profiles/\(lens)-cfv100c.photonslcc")
        let id = try LCCProfileCodec.summary(at: bundleURL).id
        let profile = try store.load(id)
        let fields = try LCCCorrectionEngine.fields(profile)
        guard let field = fields[LCCCaptureOrientation(rawValue: 1)!] else { preconditionFailure("Landscape profile required") }
        for scene in Scene.allCases {
            for shift in positions {
                try autoreleasepool {
                    let row = evaluate(lens: lens, profile: profile, field: field, scene: scene, shift: shift, directory: directory)
                    FileHandle.standardOutput.write(try encoder.encode(row) + Data([10]))
                }
            }
        }
    }
    let remaining = try fm.contentsOfDirectory(atPath: directory.path)
    precondition(remaining.isEmpty)
}
try run()
