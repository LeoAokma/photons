import Foundation
import PhotonsCore

// MARK: - ca-estimate (派单 637)
//
// Measures R/B lateral CA from an already-decoded linear buffer (never re-opens CIRAWFilter,
// never goes through CIImage). Decode failures go through the normal `die` path; a successful
// decode that finds no measurable CA still exits 0.

func cmdCaEstimate(_ a: Args) throws {
    let url = requireRaw(a)
    let scale: Float
    if let raw = a.value("--scale") {
        guard let v = Float(raw), v.isFinite, v > 0 else {
            die("bad --scale '\(raw)' (want a positive number, default 0.5)")
        }
        scale = v
    } else {
        scale = 0.5
    }
    let decoder = makeDecoder()
    let image = try decoder.decode(url, options: DecodeOptions(decoderVersion: nil, scale: scale)).oriented()
    let est = LateralCAEstimator.estimate(from: image)

    if a.has("--json") {
        let red = est?.red.map { $0 as Any } ?? NSNull()
        let blue = est?.blue.map { $0 as Any } ?? NSNull()
        // `found` means at least one channel produced a measurable α (not just "decode succeeded").
        let found = est?.red != nil || est?.blue != nil
        note(jsonLine([
            "found": found,
            "red": red,
            "blue": blue,
            "scoreRed": est?.scoreRed ?? 0.0,
            "scoreBlue": est?.scoreBlue ?? 0.0,
            "samples": est?.samples ?? 0,
        ]))
        return
    }

    guard let est else {
        note("no measurable CA")
        return
    }
    let red = est.red.map { String(format: "%.5f", $0) } ?? "none"
    let blue = est.blue.map { String(format: "%.5f", $0) } ?? "none"
    note(String(format: "ca-estimate red=%@ blue=%@ scoreRed=%.4f scoreBlue=%.4f samples=%d",
                red, blue, est.scoreRed, est.scoreBlue, est.samples))
}
