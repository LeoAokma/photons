import XCTest
import Metal
import simd
import PhotonsCore

/// 790 — the membrane runs at 127 harmonics (the non-Nyquist limit of the 256-point ring DFT),
/// the per-harmonic sums are threaded across the stats threadgroup, and the detail gain sits in
/// the membrane's rim data (`dEff = d − (g−1)·e`).
///
/// The first test builds a 512×512 clean image whose only detail is the 70th harmonic
/// `B + α·Re((u+iv)^70)` on `t < 1.05`, with the spot on a flat source. A membrane limited to
/// `n ≤ 64` cannot carry the 70θ rim variation, so the default healed-minus-clone 70θ amplitude
/// would be near zero; the 127-harmonic membrane must carry a measurable ≥ 2-code amplitude.
/// The second test pins repeated renders byte-for-byte across 1 / 3 / 8 mixed-mode spots.
final class HealMembrane127Tests: XCTestCase {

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

    // MARK: - 1. the 70th harmonic is carried by the 127-harmonic membrane

    private static let harmonicSize = 512
    private static let harmonicRadiusPx = 64.0
    private static let harmonicOrder = 70

    private func harmonicPicture() -> LinearImage {
        let w = Self.harmonicSize, h = Self.harmonicSize
        let cx = Double(w) * 0.5, cy = Double(h) * 0.5
        let r = Self.harmonicRadiusPx
        let B = 0.35, alpha = 0.12
        var rgba = [Float16](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let u = (Double(x) + 0.5 - cx) / r
                let v = (Double(y) + 0.5 - cy) / r
                let t = (u * u + v * v).squareRoot()
                var value = B
                if t < 1.05 {
                    // Re((u + iv)^70) = t^70 cos(70θ).
                    let zr = u, zi = v
                    var pr = 1.0, pi = 0.0
                    for _ in 0..<Self.harmonicOrder {
                        let nr = pr * zr - pi * zi
                        let ni = pr * zi + pi * zr
                        pr = nr; pi = ni
                    }
                    value = B + alpha * pr
                }
                let o = (y * w + x) * 4
                rgba[o] = Float16(value)
                rgba[o + 1] = Float16(value)
                rgba[o + 2] = Float16(value)
                rgba[o + 3] = 1
            }
        }
        return LinearImage(width: w, height: h, rgba: rgba,
                           colorSpace: "extendedLinearSRGB",
                           decoderVersion: "synthetic-heal-membrane127")
    }

    /// The nθ Fourier amplitude of `m = healed − clone` (luma × 255 codes) on the ring at `t`.
    private func fourier(_ healed: DisplayImage, _ clone: DisplayImage,
                         n: Int, t target: Double) -> Double {
        let w = healed.width, h = healed.height
        let cx = Double(w) * 0.5, cy = Double(h) * 0.5
        let r = Self.harmonicRadiusPx
        var sum = 0.0
        var count = 0
        for y in 0..<h {
            for x in 0..<w {
                let dx = Double(x) + 0.5 - cx, dy = Double(y) + 0.5 - cy
                let t = (dx * dx + dy * dy).squareRoot() / r
                guard abs(t - target) <= 0.01 else { continue }
                let theta = atan2(dy, dx)
                let m = (Self.luma(healed, x, y) - Self.luma(clone, x, y)) * 255.0
                sum += m * cos(Double(n) * theta)
                count += 1
            }
        }
        return count == 0 ? .nan : 2.0 * sum / Double(count)
    }

    func testMembraneCarriesHarmonicAbove64() throws {
        let image = harmonicPicture()
        let graph = try makeGraph(image, identity: "heal-membrane127")
        let center = NormalizedPoint(0.5, 0.5)
        let radius = Self.harmonicRadiusPx / Double(Self.harmonicSize)

        func document(_ mode: HealMode, id: String) -> EditModel {
            var doc = EditModel.neutral
            doc.healSpots = [HealSpot(id: id, center: center, radius: radius,
                                      sourceOffset: NormalizedPoint(-0.30, -0.30),
                                      mode: mode, feather: 0, opacity: 1)]
            return doc
        }

        let clone = try render(graph, document(.clone, id: "m127-clone"))
        let healed = try render(graph, document(.heal, id: "m127-heal"))
        let legacy = try render(graph, document(.heal, id: "m127-legacy"), legacy607c: true)

        let aNew = fourier(healed, clone, n: Self.harmonicOrder, t: 0.985)
        let aLegacy = fourier(legacy, clone, n: Self.harmonicOrder, t: 0.985)
        print(String(format: "790 MEMBRANE127 n=70 A_default=%.3f code A_legacy607c=%.4f code",
                     aNew, aLegacy))

        // 70θ is above 64, so an n ≤ 64 truncation (or the legacy n ≤ 2 fit) cannot carry it.
        XCTAssertGreaterThanOrEqual(aNew, 2.0,
                                    "127 阶膜必须能携带 70 次谐波（默认幅值 ≥ 2.0 码）")
        XCTAssertLessThanOrEqual(abs(aLegacy), abs(aNew) * 0.15,
                                 "反向门：legacy607c（n ≤ 2）的 70 次谐波幅值必须 ≤ 默认的 15%")
    }

    // MARK: - 2. determinism across 1 / 3 / 8 mixed-mode spots

    private static func hash01(_ x: Int, _ y: Int) -> Double {
        var h = UInt32(truncatingIfNeeded: x &* 73_856_093) &+ UInt32(truncatingIfNeeded: y &* 19_349_663)
        h = (h ^ (h >> 13)) &* 2_654_435_761
        h ^= h >> 16
        return Double(h % 1000) / 1000.0
    }

    private func mixedPicture(_ width: Int, _ height: Int) -> LinearImage {
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let v = 0.12 + 0.55 * (Double(x) + 0.5) / Double(width)
                    + 0.18 * (Double(y) + 0.5) / Double(height)
                    + 0.06 * Self.hash01(x, y)
                let o = (y * width + x) * 4
                let dx = Double(x) + 0.5 - 80
                let dy = Double(y) + 0.5 - 96
                let red = dx * dx + dy * dy <= 64
                rgba[o] = Float16(red ? min(0.98, v + 0.25) : min(v, 0.98))
                rgba[o + 1] = Float16(red ? 0.12 : min(v * 0.9 + 0.05, 0.98))
                rgba[o + 2] = Float16(red ? 0.10 : min(v * 0.8 + 0.1, 0.98))
                rgba[o + 3] = 1
            }
        }
        return LinearImage(width: width, height: height, rgba: rgba,
                           colorSpace: "extendedLinearSRGB",
                           decoderVersion: "synthetic-membrane127-det")
    }

    private func mixedSpots(_ n: Int) -> [HealSpot] {
        (0..<n).map { i in
            let angle = 2 * Double.pi * Double(i) / Double(max(n, 1))
            let cx = min(max(0.5 + 0.24 * cos(angle), 0.02), 0.98)
            let cy = min(max(0.5 + 0.30 * sin(angle), 0.02), 0.98)
            let mode: HealMode = i % 3 == 1 ? .clone : .heal
            let kind: HealSpotKind = i % 3 == 2 ? .redeye : .heal
            let feather: Double = i % 3 == 0 ? 0.35 : (i % 3 == 1 ? 0.0 : 0.9)
            return HealSpot(id: "m127-\(i)",
                            center: NormalizedPoint(cx, cy),
                            radius: 0.08,
                            sourceOffset: NormalizedPoint(0.06, -0.03),
                            mode: mode,
                            feather: feather,
                            opacity: 1,
                            kind: kind,
                            redThreshold: 0.2,
                            redSoftness: 0.06)
        }
    }

    func testMembrane127IsDeterministic() throws {
        let size = ImageSize(width: 256, height: 192)
        let graph = try makeGraph(mixedPicture(size.width, size.height),
                                  identity: "membrane127-det")
        for n in [1, 3, 8] {
            var doc = EditModel.neutral
            doc.sharpen.amount = 0
            doc.healSpots = mixedSpots(n)
            let a = try render(graph, doc)
            let b = try render(graph, doc)
            print("790 MEMBRANE127 det n=\(n): sha \(a.sha256())")
            XCTAssertEqual(a.rgba, b.rgba,
                           "n=\(n): every Float16 byte must be identical across renders")
            XCTAssertEqual(a.sha256(), b.sha256(),
                           "n=\(n): repeated renders must hash identically")
        }
    }
}
