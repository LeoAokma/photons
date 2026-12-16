import XCTest
import Metal
import PhotonsCore
@testable import PhotonsUI

/// 607c §4.3 — the real-photo evidence for the true `1792ae6a` baseline, as a runnable (env-gated)
/// test.
///
/// Six cells on `L1030433.dng` at `scale = 0.125`: two areas (flat stage floor / textured canopy) ×
/// three radii, each with a synthetic blemish of radius `0.9 r` painted by multiplying the linear
/// patch by 0.55. For every cell the same document is rendered through the kernels:
///
///   · `old` — `RenderOptions.healLegacy1792`: the exact `1792ae6a` arithmetic (n ≤ 1 boundary
///     plane, the document's 35 % feather used directly, no frequency split, no detail gain) plus
///     that commit's source ranking (`HealSourceSearchOptions.dcPenalty = 0`);
///   · `607c` — `RenderOptions.healLegacy607c`: the preserved 607c arithmetic (blurred
///     outside-only boundary values, n ≤ 2 low frequency, 3 px-capped feather, detail gain);
///   · `new` — the shipped 616 exact membrane (bilinear raw ring, 16 harmonics, hard edge,
///     detail-gain-matched source high frequency) and the shipped dc ranking;
///   · `disabled` — `HealHarmonic615.disabled = true`, the reverse gate that must reproduce `607c`.
///
/// ① is the boundary ring's mean jump at **`t ∈ [0.77, 0.92]`** against `t ∈ [1.05, 1.15]` — a
/// geometry-fixed ruler, so it cannot depend on which seam cap the kernel happens to use. On the old
/// arm the flat `r = 0.012` cell reads ≈13.2 codes, reproducing §2.3's recorded 12.93 and proving the
/// old arm is the 1792 kernel (a later build reads 4–5). The 3 px-cap-relative ring is printed as
/// `cap_new/cap_old` for diagnosis only. ② is the shipped 1-px gradient ratio at the rim.
///
/// 616 — the truth criterion is `toneErr`: each arm's mean display luma inside `t ≤ 0.85` against
/// the unblemished `clean` frame's mean inside the same disc. Cells where `607c`'s ring `jump` is
/// tiny because the clean frame itself has an inside/outside gradient (e.g. flat r=0.025,
/// `clean_jump ≈ −8`) are rewarded for a cancellation, which `toneErr` exposes.
///
///   · `a` — per cell `toneErr_new ≤ toneErr_607c + 2.0` codes;
///   · `b` — six-cell mean `toneErr_new ≤ 0.85 × toneErr_607c`;
///   · `c` — reverse gate: with `HealHarmonic615.disabled = true` the new arm equals `607c`, so
///     `mean(toneErr_disabled) > 0.85 × mean(toneErr_607c)` is explicitly red.
///
/// Gate: `PHOTONS_TEST_RAW` unset ⇒ `XCTSkip`, so a checkout without the user's RAW stays green.
final class HealBrush607RealPhotoTests: XCTestCase {

    private static func luma(_ p: [Float16], _ w: Int, _ x: Int, _ y: Int) -> Double {
        let o = (y * w + x) * 4
        return 0.2126 * Double(p[o]) + 0.7152 * Double(p[o + 1]) + 0.0722 * Double(p[o + 2])
    }

    private static func percentile(_ values: [Double], _ p: Double) -> Double {
        guard !values.isEmpty else { return .nan }
        let sorted = values.sorted()
        let i = min(sorted.count - 1, max(0, Int((p * Double(sorted.count - 1)).rounded())))
        return sorted[i]
    }

    /// The destination with a synthetic blemish: the linear RGB inside `0.9 r` is multiplied by 0.55.
    private func blemished(_ image: LinearImage, center: NormalizedPoint,
                           radius: Double) -> LinearImage {
        let w = image.width, h = image.height
        let r = radius * Double(min(w, h))
        let cx = center.x * Double(w), cy = center.y * Double(h)
        var rgba = image.rgba
        for y in 0..<h {
            for x in 0..<w {
                let dx = Double(x) + 0.5 - cx, dy = Double(y) + 0.5 - cy
                guard (dx * dx + dy * dy).squareRoot() < r * 0.9 else { continue }
                let o = (y * w + x) * 4
                rgba[o] = Float16(Double(rgba[o]) * 0.55)
                rgba[o + 1] = Float16(Double(rgba[o + 1]) * 0.55)
                rgba[o + 2] = Float16(Double(rgba[o + 2]) * 0.55)
            }
        }
        return LinearImage(width: w, height: h, rgba: rgba,
                           colorSpace: image.colorSpace, decoderVersion: "607-real2-blemish")
    }

    private func render(_ graph: RenderGraph, _ doc: EditModel,
                        legacy: Bool = false, legacy607c: Bool = false,
                        frequency: Bool? = nil) throws -> ([Float16], Int, Int) {
        var options = RenderOptions(scale: 1, useCache: false, wantsPixels: true)
        options.healLegacy1792 = legacy
        options.healLegacy607c = legacy607c
        if legacy { options.healFrequencySeparation = false }
        if let frequency { options.healFrequencySeparation = frequency }
        let out = try XCTUnwrap(graph.render(doc, options: options).display)
        return (out.rgba, out.width, out.height)
    }

    /// Mean display luma (in 8-bit codes) inside `t ≤ 0.85` of the spot centre.
    private func interiorMean(_ frame: ([Float16], Int, Int), center: NormalizedPoint,
                              radius: Double) -> Double {
        let (p, w, h) = frame
        let r = radius * Double(min(w, h))
        let cx = center.x * Double(w), cy = center.y * Double(h)
        var sum = 0.0, n = 0.0
        for y in 2..<(h - 2) {
            for x in 2..<(w - 2) {
                let dx = Double(x) + 0.5 - cx, dy = Double(y) + 0.5 - cy
                let t = (dx * dx + dy * dy).squareRoot() / r
                guard t <= 0.85 else { continue }
                sum += Self.luma(p, w, x, y) * 255
                n += 1
            }
        }
        return sum / max(n, 1)
    }

    /// The clean frame's own signed seam gradient (`t ∈ [0.77, 0.92]` minus `t ∈ [1.05, 1.15]`,
    /// display codes). Used to explain cells where 607c's near-zero `jump` is a cancellation.
    private func cleanJump(_ frame: ([Float16], Int, Int), center: NormalizedPoint,
                           radius: Double) -> Double {
        let (p, w, h) = frame
        let r = radius * Double(min(w, h))
        let cx = center.x * Double(w), cy = center.y * Double(h)
        var boundary = 0.0, boundaryN = 0.0, outer = 0.0, outerN = 0.0
        for y in 2..<(h - 2) {
            for x in 2..<(w - 2) {
                let dx = Double(x) + 0.5 - cx, dy = Double(y) + 0.5 - cy
                let t = (dx * dx + dy * dy).squareRoot() / r
                let v = Self.luma(p, w, x, y) * 255
                if t >= 1.05, t <= 1.15 { outer += v; outerN += 1 }
                if t >= 0.77, t <= 0.92 { boundary += v; boundaryN += 1 }
            }
        }
        return boundary / max(boundaryN, 1) - outer / max(outerN, 1)
    }

    /// ① the boundary ring's mean against the ring just outside the spot, on a geometry-fixed ruler;
    /// ② the rim's 1-px gradient 95th percentile against the surrounding annulus. `capJump` repeats
    /// ① on the 3 px-cap-relative ring as a diagnostic (it depends on the kernel's seam cap, so it is
    /// not the acceptance number).
    private func numbers(_ healed: ([Float16], Int, Int), center: NormalizedPoint,
                         radius: Double) -> (jump: Double, gradient: Double, capJump: Double) {
        let (p, w, h) = healed
        let r = radius * Double(min(w, h))
        let cx = center.x * Double(w), cy = center.y * Double(h)
        let cover = max(0.0, 1.0 - 3.0 / r)
        let cap0 = max(0.0, cover - 0.12)
        let cap1 = max(cap0 + 1e-9, cover - 0.02)
        var boundary = 0.0, boundaryN = 0.0, outer = 0.0, outerN = 0.0
        var cap = 0.0, capN = 0.0
        var ring: [Double] = [], around: [Double] = []
        for y in 2..<(h - 2) {
            for x in 2..<(w - 2) {
                let dx = Double(x) + 0.5 - cx, dy = Double(y) + 0.5 - cy
                let t = (dx * dx + dy * dy).squareRoot() / r
                let v = Self.luma(p, w, x, y) * 255
                if t >= cap0, t <= cap1 { cap += v; capN += 1 }
                if t >= 1.05, t <= 1.15 { outer += v; outerN += 1 }
                if t >= 0.77, t <= 0.92 { boundary += v; boundaryN += 1 }
                let gx = (Self.luma(p, w, x + 1, y) - Self.luma(p, w, x - 1, y)) * 255
                let gy = (Self.luma(p, w, x, y + 1) - Self.luma(p, w, x, y - 1)) * 255
                let g = (gx * gx + gy * gy).squareRoot()
                if t >= 0.97, t <= 1.03 { ring.append(g) }
                if t >= 1.08, t <= 1.28 { around.append(g) }
            }
        }
        let outerMean = outer / max(outerN, 1)
        return (abs(boundary / max(boundaryN, 1) - outerMean),
                Self.percentile(ring, 0.95) / max(Self.percentile(around, 0.95), 1e-9),
                abs(cap / max(capN, 1) - outerMean))
    }

    func testRealPhotoSixCellSeam() throws {
        guard let path = ProcessInfo.processInfo.environment["PHOTONS_TEST_RAW"],
              FileManager.default.fileExists(atPath: path) else {
            throw XCTSkip("no RAW fixture; set PHOTONS_TEST_RAW")
        }
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }

        let image = try RAWDecoder()
            .decode(URL(fileURLWithPath: path), options: DecodeOptions(decoderVersion: nil, scale: 0.125))
            .oriented()
        let areas: [(String, NormalizedPoint)] = [
            ("flat", NormalizedPoint(0.18, 0.62)),
            ("texture", NormalizedPoint(0.24, 0.22)),
        ]
        let radii: [Double] = [0.012, 0.025, 0.050]
        var oldOptions = HealSourceSearchOptions.standard
        oldOptions.dcPenalty = 0
        let newOptions = HealSourceSearchOptions.standard

        var passes = 0
        var cells = 0
        var newJumps: [Double] = []
        var old607cJumps: [Double] = []
        var disabledJumps: [Double] = []
        var newTones: [Double] = []
        var old607cTones: [Double] = []
        var disabledTones: [Double] = []
        var newSmallerThan607c = 0
        defer { HealHarmonic615.disabled = false }
        HealHarmonic615.disabled = false
        // The unblemished photo rendered through the same display pipeline is the truth reference.
        let cleanGraph = try RenderGraph(input: RenderInput(image: image, identity: "607-real2-clean"))
        let cleanFrame = try render(cleanGraph, EditModel.neutral)
        for (name, center) in areas {
            for radius in radii {
                let frame = blemished(image, center: center, radius: radius)
                let graph = try RenderGraph(input: RenderInput(image: frame, identity: "607-real2"))
                let cleanMean = interiorMean(cleanFrame, center: center, radius: radius)
                let cleanJ = cleanJump(cleanFrame, center: center, radius: radius)
                let oldSearch = HealSpot.searchSource(in: frame, center: center,
                                                      radius: radius, options: oldOptions)
                let newSearch = HealSpot.searchSource(in: frame, center: center,
                                                      radius: radius, options: newOptions)
                func document(_ source: NormalizedPoint, id: String) -> EditModel {
                    var doc = EditModel.neutral
                    doc.healSpots = [HealSpot(id: id, center: center, radius: radius,
                                              sourceOffset: source, mode: .heal,
                                              feather: HealSpot.defaultFeather, opacity: 1,
                                              healSpace: .sourceV2)]
                    return doc
                }
                let oldNumbers = numbers(try render(graph, document(oldSearch.offset, id: "h-old"),
                                                    legacy: true),
                                         center: center, radius: radius)
                let newFrame = try render(graph, document(newSearch.offset, id: "h-new"))
                let newNumbers = numbers(newFrame, center: center, radius: radius)
                let newTone = abs(interiorMean(newFrame, center: center, radius: radius) - cleanMean)
                let old607cFrame = try render(graph, document(newSearch.offset, id: "h-607c"),
                                               legacy607c: true)
                let old607cNumbers = numbers(old607cFrame, center: center, radius: radius)
                let old607cTone = abs(interiorMean(old607cFrame, center: center, radius: radius)
                                      - cleanMean)
                let oldKernelNewSource = numbers(try render(graph, document(newSearch.offset, id: "h-on"),
                                                            legacy: true),
                                                 center: center, radius: radius)
                let newKernelOldSource = numbers(try render(graph, document(oldSearch.offset, id: "h-no")),
                                                 center: center, radius: radius)
                let newOff = numbers(try render(graph, document(newSearch.offset, id: "h-off"),
                                                frequency: false),
                                     center: center, radius: radius)
                var disabledFrame: ([Float16], Int, Int)
                do {
                    HealHarmonic615.disabled = true
                    defer { HealHarmonic615.disabled = false }
                    disabledFrame = try render(graph, document(newSearch.offset, id: "h-disabled"))
                }
                let disabledNumbers = numbers(disabledFrame, center: center, radius: radius)
                let disabledTone = abs(interiorMean(disabledFrame, center: center, radius: radius)
                                       - cleanMean)
                cells += 1
                newJumps.append(newNumbers.jump)
                old607cJumps.append(old607cNumbers.jump)
                disabledJumps.append(disabledNumbers.jump)
                newTones.append(newTone)
                old607cTones.append(old607cTone)
                disabledTones.append(disabledTone)
                if newNumbers.jump < old607cNumbers.jump { newSmallerThan607c += 1 }
                if newNumbers.jump <= oldNumbers.jump * 0.5 { passes += 1 }
                print(String(format: "607 REAL2 %@ r=%.3f jump_new=%.2f jump_607c=%.2f "
                             + "jump_old=%.2f g95_new=%.2fx g95_607c=%.2fx g95_old=%.2fx "
                             + "clean_jump=%.2f tone_new=%.2f tone_607c=%.2f "
                             + "cap_new=%.2f cap_old=%.2f cross(ok_ns=%.2f nk_os=%.2f) "
                             + "off=%.2f cap_off=%.2f off_old=(%.3f,%.3f) off_new=(%.3f,%.3f)",
                             name, radius,
                             newNumbers.jump, old607cNumbers.jump, oldNumbers.jump,
                             newNumbers.gradient, old607cNumbers.gradient, oldNumbers.gradient,
                             cleanJ, newTone, old607cTone,
                             newNumbers.capJump, oldNumbers.capJump,
                             oldKernelNewSource.jump, newKernelOldSource.jump,
                             newOff.jump, newOff.capJump,
                             oldSearch.offset.x, oldSearch.offset.y,
                             newSearch.offset.x, newSearch.offset.y))

                XCTAssertLessThanOrEqual(newNumbers.jump, oldNumbers.jump + 1e-9,
                                         "\(name) r=\(radius)：① 不得比旧值更差")
                XCTAssertLessThanOrEqual(newNumbers.gradient, 1.2,
                                         "\(name) r=\(radius)：② 环内梯度 95 分位必须 ≤ 1.2× 周围")
                // 616 — clean 帧真值：每格色调误差不得比 607c 差超过 2 码（探针最坏格 +1.34）。
                XCTAssertLessThanOrEqual(newTone, old607cTone + 2.0,
                                         "\(name) r=\(radius)：616 toneErr 不得比 607c 差超过 2 码")
                // Reverse gate ③: the disabled gate must reproduce 607c exactly (the condition 2/3
                // assertions below are therefore false under it).
                XCTAssertEqual(disabledNumbers.jump, old607cNumbers.jump, accuracy: 1e-9,
                               "\(name) r=\(radius)：HealHarmonic615.disabled 必须等于旧 607c 臂")
                // Reverse gate ①: with the 607c frequency split off, the textured cells must be
                // worse than the shipped kernel (the plane alone cannot match the tone around a
                // textured blemish). Kept on the fixed ruler, like the acceptance number.
                if name == "texture" {
                    XCTAssertGreaterThan(newOff.jump, newNumbers.jump,
                                         "反证：关掉频率分离后纹理格必须变差")
                }
                if name == "flat", radius == 0.012 {
                    // The anti-false-baseline self-check: the true 1792ae6a kernel (n ≤ 1, raw
                    // feather) must leave the ~12–13 code jump §2.3 recorded. A 4–5 code reading
                    // means the old arm is still a later build and the whole table is void.
                    XCTAssertGreaterThan(oldNumbers.jump, 10.0,
                                         "old 臂必须是 1792ae6a：flat r=0.012 的跳变应 ≈12–13 码")
                    XCTAssertLessThan(oldNumbers.jump, 16.0,
                                      "old 臂必须是 1792ae6a：flat r=0.012 的跳变应 ≈12–13 码")
                }
                if radius == 0.012 {
                    XCTAssertLessThanOrEqual(newNumbers.jump, old607cNumbers.jump * 0.5,
                                             "\(name) r=0.012：616 jump 必须 ≤ 607c 的 0.5×")
                }
            }
        }
        print("607 REAL2 passes \(passes)/\(cells) (need >= 4/6)")
        XCTAssertGreaterThanOrEqual(passes, 4, "① 至少 4/6 格降 ≥ 50%")

        // 616 aggregate assertions over the six cells.
        let meanNew = newJumps.reduce(0, +) / Double(newJumps.count)
        let mean607c = old607cJumps.reduce(0, +) / Double(old607cJumps.count)
        let meanDisabled = disabledJumps.reduce(0, +) / Double(disabledJumps.count)
        let meanToneNew = newTones.reduce(0, +) / Double(newTones.count)
        let meanTone607c = old607cTones.reduce(0, +) / Double(old607cTones.count)
        let meanToneDisabled = disabledTones.reduce(0, +) / Double(disabledTones.count)
        print(String(format: "616 REAL2 smaller=%d/%d mean_new=%.2f mean_607c=%.2f "
                     + "mean_disabled=%.2f mean_tone_new=%.2f mean_tone_607c=%.2f "
                     + "mean_tone_disabled=%.2f",
                     newSmallerThan607c, cells, meanNew, mean607c, meanDisabled,
                     meanToneNew, meanTone607c, meanToneDisabled))
        XCTAssertGreaterThanOrEqual(newSmallerThan607c, 4,
                                    "② 至少 4/6 格 jump_new < jump_607c")
        XCTAssertLessThanOrEqual(meanNew, mean607c * 0.75,
                                 "③ 六格均值 jump_new ≤ 0.75 × jump_607c")
        // Reverse gate ③, explicitly red without the membrane: mean(disabled) == mean(607c) is
        // > 0.75 × mean(607c), so condition ③ above cannot pass.
        XCTAssertGreaterThan(meanDisabled, mean607c * 0.75,
                             "反向门：关闭 616 膜后 mean(disabled) 必须 > 0.75×mean(607c)，条件 ③ 必红")
        XCTAssertLessThanOrEqual(meanToneNew, meanTone607c * 0.85,
                                 "④ 六格均值 toneErr_new ≤ 0.85 × toneErr_607c")
        // Reverse gate ④, explicitly red without the membrane: mean(toneDisabled) ==
        // mean(tone607c) is > 0.85 × meanTone607c, so condition ④ cannot pass.
        XCTAssertGreaterThan(meanToneDisabled, meanTone607c * 0.85,
                             "反向门：关闭 616 膜后 meanToneDisabled 必须 > 0.85×meanTone607c，条件 ④ 必红")
    }
}
