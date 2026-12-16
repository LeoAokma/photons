import XCTest
import Metal
import simd
import PhotonsCore

/// 616 — the exact harmonic membrane and the legacy-607c switch.
///
/// The first test builds a fixture whose clean picture is a single harmonic polynomial,
/// `B + α·Re((u + iv)^6)` inside `t < 1.05`, with a darker disk (`×0.55`) inside `t < 0.85`. The
/// clean boundary values on `t = 1` are `α·cos 6θ`, so the exact membrane must be
/// `α·t⁶·cos 6θ`: its 6θ Fourier amplitude grows as `t⁶` (ratio `(0.85/0.60)⁶`). The old `n ≤ 2`
/// truncation cannot represent a 6th harmonic, so the reverse gate (`HealHarmonic615.disabled`)
/// removes it.
///
/// The second test checks that `RenderOptions.healLegacy607c` really restores the old 607c
/// arithmetic on the same synthetic seam fixture: the default (hard edge, exact membrane) leaves a
/// significantly smaller seam jump than the legacy 607c arm.
final class HealHarmonic615Tests: XCTestCase {

    private func makeGraph(_ image: LinearImage, identity: String) throws -> RenderGraph {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        return try RenderGraph(input: RenderInput(image: image, identity: identity))
    }

    private func render(_ graph: RenderGraph, _ doc: EditModel,
                        legacy607c: Bool = false) throws -> DisplayImage {
        var options = RenderOptions(scale: 1, useCache: false, wantsPixels: true)
        options.healLegacy607c = legacy607c
        return try XCTUnwrap(graph.render(doc, options: options).display)
    }

    private static func luma(_ img: DisplayImage, _ x: Int, _ y: Int) -> Double {
        let o = (y * img.width + x) * 4
        return 0.2126 * Double(img.rgba[o]) + 0.7152 * Double(img.rgba[o + 1])
            + 0.0722 * Double(img.rgba[o + 2])
    }

    // MARK: - 1. the 6th harmonic extension

    private static let harmonicSize = 256
    private static let harmonicRadiusPx = 20.0

    private func harmonicPicture() -> LinearImage {
        let w = Self.harmonicSize, h = Self.harmonicSize
        let cx = Double(w) * 0.5, cy = Double(h) * 0.5
        let r = Self.harmonicRadiusPx
        let B = 0.30, alpha = 0.06
        var rgba = [Float16](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let u = (Double(x) + 0.5 - cx) / r
                let v = (Double(y) + 0.5 - cy) / r
                let t = (u * u + v * v).squareRoot()
                var value = B
                if t < 1.05 {
                    // Re((u + iv)^6) = t^6 cos(6θ), a harmonic polynomial.
                    let zr = u, zi = v
                    var pr = u, pi = v
                    for _ in 0..<5 {
                        let nr = pr * zr - pi * zi
                        let ni = pr * zi + pi * zr
                        pr = nr; pi = ni
                    }
                    value = B + alpha * pr
                }
                if t < 0.85 { value *= 0.55 }
                let o = (y * w + x) * 4
                rgba[o] = Float16(value)
                rgba[o + 1] = Float16(value)
                rgba[o + 2] = Float16(value)
                rgba[o + 3] = 1
            }
        }
        return LinearImage(width: w, height: h, rgba: rgba,
                           colorSpace: "extendedLinearSRGB",
                           decoderVersion: "synthetic-heal-harmonic615")
    }

    /// The 6θ Fourier amplitude of `m = healed − clone` (luma × 255 codes) on a ring at `t`.
    private func fourier6(_ healed: DisplayImage, _ clone: DisplayImage, t target: Double) -> Double {
        let w = healed.width, h = healed.height
        let cx = Double(w) * 0.5, cy = Double(h) * 0.5
        let r = Self.harmonicRadiusPx
        var sum = 0.0
        var n = 0
        for y in 0..<h {
            for x in 0..<w {
                let dx = Double(x) + 0.5 - cx, dy = Double(y) + 0.5 - cy
                let t = (dx * dx + dy * dy).squareRoot() / r
                guard abs(t - target) <= 0.05 else { continue }
                let theta = atan2(dy, dx)
                let m = (Self.luma(healed, x, y) - Self.luma(clone, x, y)) * 255.0
                sum += m * cos(6.0 * theta)
                n += 1
            }
        }
        return n == 0 ? .nan : 2.0 * sum / Double(n)
    }

    func testHarmonicExtensionReproducesHigherHarmonics() throws {
        defer { HealHarmonic615.disabled = false }
        HealHarmonic615.disabled = false

        let image = harmonicPicture()
        let graph = try makeGraph(image, identity: "heal-harmonic615")
        let center = NormalizedPoint(0.5, 0.5)
        let radius = Self.harmonicRadiusPx / Double(Self.harmonicSize)
        let offset = NormalizedPoint(0.25, 0)

        func document(_ mode: HealMode, id: String) -> EditModel {
            var doc = EditModel.neutral
            doc.healSpots = [HealSpot(id: id, center: center, radius: radius,
                                      sourceOffset: offset, mode: mode, feather: 0,
                                      opacity: 1, healSpace: .sourceV2)]
            return doc
        }

        let clone = try render(graph, document(.clone, id: "h-harm-clone"))
        let healed = try render(graph, document(.heal, id: "h-harm-heal"))
        let a060 = fourier6(healed, clone, t: 0.60)
        let a085 = fourier6(healed, clone, t: 0.85)
        let ratio = a085 / max(a060, 1e-9)
        print(String(format: "616 HARMONIC A(0.85)=%.3f code A(0.60)=%.3f ratio=%.3f",
                     a085, a060, ratio))

        XCTAssertGreaterThanOrEqual(a085, 1.0,
                                    "精确膜在第 6 谐波上必须有可测幅值 A(0.85) ≥ ~1 码")
        XCTAssertGreaterThanOrEqual(ratio, 5.0,
                                    "t⁶ 律：A(0.85)/A(0.60) 应在 (0.85/0.60)⁶ ≈ 8.1 附近")
        XCTAssertLessThanOrEqual(ratio, 9.5,
                                 "t⁶ 律：A(0.85)/A(0.60) 应在 (0.85/0.60)⁶ ≈ 8.1 附近")

        // Reverse gate: forcing the preserved 607c arithmetic (n ≤ 2, blurred ring) drops the 6θ
        // amplitude by more than 10×. First quote: the acceptance must go red without the membrane.
        HealHarmonic615.disabled = true
        let disabledHealed = try render(graph, document(.heal, id: "h-harm-disabled"))
        let disabledA085 = fourier6(disabledHealed, clone, t: 0.85)
        print(String(format: "616 HARMONIC disabled A(0.85)=%.4f (new %.3f)",
                     disabledA085, a085))
        XCTAssertLessThan(disabledA085, a085 * 0.1,
                          "反向门：关闭 616 膜（退回 607c n≤2）后 6θ 幅值必须比新值小 10× 以上")
    }

    // MARK: - 2. the legacy-607c switch

    private static let seamSize = ImageSize(width: 320, height: 240)
    private static let seamRadiusPx = 10.0
    private static let seamOffsetPx = 60.0

    private func seamPicture() -> LinearImage {
        let w = Self.seamSize.width, h = Self.seamSize.height
        let cx = Double(w) * 0.5, cy = Double(h) * 0.5
        let r = Self.seamRadiusPx
        var rgba = [Float16](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                var v = 0.38
                let dx = Double(x) + 0.5 - cx, dy = Double(y) + 0.5 - cy
                if (dx * dx + dy * dy).squareRoot() < r * 0.9 { v *= 0.55 }
                let o = (y * w + x) * 4
                rgba[o] = Float16(v); rgba[o + 1] = Float16(v)
                rgba[o + 2] = Float16(v); rgba[o + 3] = 1
            }
        }
        return LinearImage(width: w, height: h, rgba: rgba,
                           colorSpace: "extendedLinearSRGB",
                           decoderVersion: "synthetic-heal-seam615")
    }

    private func seamJump(_ img: DisplayImage) -> Double {
        let w = img.width, h = img.height
        let cx = Double(w) * 0.5, cy = Double(h) * 0.5
        let r = Self.seamRadiusPx
        var inner = 0.0, outer = 0.0, innerN = 0.0, outerN = 0.0
        for y in 0..<h {
            for x in 0..<w {
                let dx = Double(x) + 0.5 - cx, dy = Double(y) + 0.5 - cy
                let t = (dx * dx + dy * dy).squareRoot() / r
                let v = Self.luma(img, x, y) * 255
                if t >= 0.70, t <= 0.85 { inner += v; innerN += 1 }
                if t >= 1.05, t <= 1.15 { outer += v; outerN += 1 }
            }
        }
        return abs(inner / max(innerN, 1) - outer / max(outerN, 1))
    }

    func testLegacy607cFlagRestoresTheOldSeamJump() throws {
        defer { HealHarmonic615.disabled = false }
        HealHarmonic615.disabled = false

        let image = seamPicture()
        let graph = try makeGraph(image, identity: "heal-seam615")
        var doc = EditModel.neutral
        doc.healSpots = [HealSpot(id: "h-seam615",
                                  center: NormalizedPoint(0.5, 0.5),
                                  radius: Self.seamRadiusPx / Double(min(Self.seamSize.width,
                                                                          Self.seamSize.height)),
                                  sourceOffset: NormalizedPoint(Self.seamOffsetPx / Double(min(Self.seamSize.width,
                                                                                               Self.seamSize.height)), 0),
                                  mode: .heal, feather: HealSpot.defaultFeather,
                                  opacity: 1, healSpace: .sourceV2)]

        let newJump = seamJump(try render(graph, doc))
        let legacyJump = seamJump(try render(graph, doc, legacy607c: true))
        HealHarmonic615.disabled = true
        let gatedJump = seamJump(try render(graph, doc))
        HealHarmonic615.disabled = false

        print(String(format: "616 LEGACY607C jump_new=%.2f jump_607c=%.2f",
                     newJump, legacyJump))
        XCTAssertLessThan(newJump, legacyJump * 0.5,
                          "默认精确膜 + 硬边的接缝跳变必须显著小于 healLegacy607c=true 的旧 607c")
        XCTAssertEqual(gatedJump, legacyJump, accuracy: 1e-9,
                       "HealHarmonic615.disabled 必须等价于 healLegacy607c=true")
    }
}
