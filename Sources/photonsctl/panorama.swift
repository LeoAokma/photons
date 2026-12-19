import Foundation
import PhotonsCore
import PhotonsCatalog
import PhotonsPanorama

// MARK: - photonsctl panorama stitch

func cmdPanorama(_ a: Args) throws {
    guard let sub = a.positional.first else {
        die("panorama needs a subcommand: stitch")
    }
    guard sub == "stitch" else {
        die("panorama needs a subcommand: stitch")
    }
    guard let projectionRaw = a.value("--projection") else {
        die("panorama stitch requires --projection <perspective|spherical|cylindrical>")
    }
    guard let projection = RotationPanoramaProjection(rawValue: projectionRaw) else {
        die("--projection must be perspective, spherical or cylindrical")
    }
    let scale: Double
    if let raw = a.value("--scale") {
        guard let value = Double(raw), value.isFinite, value >= 0.05, value <= 8 else {
            die("--scale must be a number in [0.05, 8]")
        }
        scale = value
    } else {
        scale = 1.0
    }
    var focal35: Double?
    if let raw = a.value("--focal35") {
        guard let value = Double(raw), value.isFinite, value > 0 else {
            die("--focal35 must be a positive number")
        }
        focal35 = value
    }
    var importMode: ManagementMode?
    if let raw = a.value("--mode") {
        guard let mode = ManagementMode(rawValue: raw) else {
            die("--mode must be copy or reference")
        }
        importMode = mode
    }

    guard a.positional.count >= 4 else {
        die("panorama stitch <out.dng> <input> <input> [<input> ...]")
    }
    let outURL = URL(fileURLWithPath: (a.positional[1] as NSString).expandingTildeInPath)
    guard outURL.pathExtension.lowercased() == "dng" else {
        die("panorama stitch output must end in .dng")
    }
    let inputPaths = Array(a.positional.dropFirst(2))
    guard inputPaths.count >= 2 else {
        die("panorama stitch needs at least 2 inputs")
    }
    guard inputPaths.count <= 16 else {
        die("panorama stitch supports at most 16 inputs")
    }
    let inputURLs = inputPaths.map {
        URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath)
    }
    let fm = FileManager.default
    for input in inputURLs {
        guard fm.fileExists(atPath: input.path) else {
            die("no such input: \(input.path)")
        }
        if input.standardizedFileURL == outURL.standardizedFileURL {
            die("output must not overwrite an input: \(input.path)")
        }
    }

    var options = RotationPanoramaOptions()
    options.projection = projection
    options.outputScale = scale
    options.focal35mmOverride = focal35

    let engine = RotationPanoramaEngine()
    let plan = try engine.analyze(urls: inputURLs, options: options) { line in
        note("panorama  \(line)")
    }
    try RotationPanoramaDNG.write(plan: plan, to: outURL) { line in
        note("write     \(line)")
    }

    note("projection  \(projectionRaw)")
    note("canvas      \(plan.canvas.width) x \(plan.canvas.height)")
    note("frames      \(plan.sources.count)")
    note(String(format: "hfov/vfov   %.2f° / %.2f°",
                plan.canvas.hfovDegrees, plan.canvas.vfovDegrees))
    note(String(format: "residual    %.3f px", plan.registrationMedianResidual))
    let gains = plan.exposureGains.map { String(format: "%.4f", $0) }.joined(separator: ",")
    note("gains       \(gains)")
    note("dng         \(outURL.path)")

    if let package = a.value("--library") {
        let packageURL = URL(fileURLWithPath: (package as NSString).expandingTildeInPath)
        let catalog = try Catalog.open(at: packageURL)
        var importOptions = ImportOptions()
        importOptions.mode = importMode ?? .copy
        let service = ImportService(catalog: catalog)
        let summary = try service.run(sources: [outURL], options: importOptions) { line in
            note(line)
        }
        note("import      session \(summary.sessionId) · \(summary.text)")
        if summary.failed > 0 { exit(2) }
    }
}
