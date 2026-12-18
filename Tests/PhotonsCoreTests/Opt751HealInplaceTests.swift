import XCTest
import Metal
import simd
@testable import PhotonsCore

/// 751 — the default C0 heal path now reads and writes `out` in place through
/// `s1_9_heal_apply_inplace` instead of allocating a whole-source scratch texture per spot and
/// blitting each bbox back. This suite pins the new path byte-for-byte against the retained
/// pre-751 scratch path (`RenderOptions.healLegacyScratchApply`) and against hashes captured from
/// the old implementation, across 1 / 3 / 8 spots and both membrane and legacy-607c arithmetic.
final class Opt751HealInplaceTests: XCTestCase {

    private static func hash01(_ x: Int, _ y: Int) -> Double {
        var h = UInt32(truncatingIfNeeded: x &* 73_856_093) &+ UInt32(truncatingIfNeeded: y &* 19_349_663)
        h = (h ^ (h >> 13)) &* 2_654_435_761
        h ^= h >> 16
        return Double(h % 1000) / 1000.0
    }

    private func picture(_ width: Int, _ height: Int) -> LinearImage {
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let v = 0.12 + 0.55 * (Double(x) + 0.5) / Double(width)
                    + 0.18 * (Double(y) + 0.5) / Double(height)
                    + 0.06 * Self.hash01(x, y)
                let o = (y * width + x) * 4
                // A small reddish disk gives the red-eye gate real work.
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
                           decoderVersion: "synthetic-opt751")
    }

    private func spots(_ n: Int) -> [HealSpot] {
        (0..<n).map { i in
            let angle = 2 * Double.pi * Double(i) / Double(max(n, 1))
            let cx = min(max(0.5 + 0.24 * cos(angle), 0.02), 0.98)
            let cy = min(max(0.5 + 0.30 * sin(angle), 0.02), 0.98)
            let mode: HealMode = i % 3 == 1 ? .clone : .heal
            let kind: HealSpotKind = i % 3 == 2 ? .redeye : .heal
            let feather: Double = i % 3 == 0 ? 0.35 : (i % 3 == 1 ? 0.0 : 0.9)
            return HealSpot(id: "opt751-\(i)",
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

    private func makeGraph() throws -> RenderGraph {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        let size = ImageSize(width: 256, height: 192)
        return try RenderGraph(input: RenderInput(image: picture(size.width, size.height),
                                                  identity: "opt751"))
    }

    private struct Variant {
        let name: String
        let legacy607c: Bool
        let withoutBoundary: Bool
    }

    private static let variants: [Variant] = [
        Variant(name: "membrane", legacy607c: false, withoutBoundary: false),
        Variant(name: "legacy607c", legacy607c: true, withoutBoundary: false),
        Variant(name: "no-boundary", legacy607c: false, withoutBoundary: true),
    ]

    private func render(_ graph: RenderGraph, _ doc: EditModel, _ variant: Variant,
                        legacyScratch: Bool) throws -> DisplayImage {
        var o = RenderOptions(scale: 1, useCache: false, wantsPixels: true)
        o.healLegacy607c = variant.legacy607c
        o.healWithoutBoundaryMatch = variant.withoutBoundary
        o.healLegacyScratchApply = legacyScratch
        return try XCTUnwrap(graph.render(doc, options: o).display)
    }

    func testInplaceMatchesScratchPathByteForByteAndFrozenHashes() throws {
        let graph = try makeGraph()
        // Captured from the pre-751 scratch + blit implementation.
        let expected: [String: String] = [
            "membrane-n1": "59df9afdc50779bc1382b326716285c8a78685a87935f4f0de88be0517cfb6e6",
            "membrane-n3": "b0953c0a2e7c24fffc2458f041cecaba49b34b9d0303ed5519b371726fa5ffd6",
            "membrane-n8": "da529feb82dd2e009df27ae339143569998abbebfc5e92d6032f8beb26a5cf0c",
            "legacy607c-n1": "25a46177e5f9adc8c47c0f316a04d39c977b9bd6d7c6b1a70240e9747b5d7c74",
            "legacy607c-n3": "e1775fe7808e3d53596570c380b3a2adb9d085073910f21210bf1350d9f3707e",
            "legacy607c-n8": "ecf220cb70705fba43906a96dd3c0ede78a655a6cc1b188e23536e70d291ebed",
            "no-boundary-n1": "305e4523207f1fbdb6312581f58102f36ac5559ed661ea8ccfb5739862fb99fd",
            "no-boundary-n3": "99612ade1349460755bb4f3044aad2e691904198457fe6f6d64ce16b83b5867c",
            "no-boundary-n8": "e80d01b0e7921c4b546bf1c7e5b1416d21c29d135fd2d1c6543b5429c8d56983",
        ]

        var plain = EditModel.neutral
        plain.sharpen.amount = 0
        let plainSHA = try render(graph, plain, Self.variants[0], legacyScratch: false).sha256()
        XCTAssertNotEqual(plainSHA, expected["membrane-n1"], "the spots must actually change the frame")

        for variant in Self.variants {
            for n in [1, 3, 8] {
                var doc = EditModel.neutral
                doc.sharpen.amount = 0
                doc.healSpots = spots(n)
                let fresh = try render(graph, doc, variant, legacyScratch: false)
                let legacy = try render(graph, doc, variant, legacyScratch: true)
                let key = "\(variant.name)-n\(n)"
                let actual = fresh.sha256()
                print("opt751 \(key): inplace \(actual) / scratch \(legacy.sha256())")
                XCTAssertEqual(actual, legacy.sha256(),
                               "\(key): in-place output must equal scratch+blit byte-for-byte")
                XCTAssertEqual(fresh.rgba, legacy.rgba,
                               "\(key): every Float16 byte must match the old scratch path")
                let pinned = try XCTUnwrap(expected[key], "missing frozen hash for \(key)")
                XCTAssertEqual(actual, pinned, "\(key): frozen pre-751 SHA changed")
            }
        }
    }

    /// `PHOTONS_BENCH=1` gated: the in-place path removes one whole-source scratch allocation and
    /// one compute+blit pair per spot. Measure best-of-7 at 4.10 Mpx for 1 / 3 / 8 spots and assert
    /// the shipped path is not slower than the pre-751 scratch path on the same document.
    func testBenchmarkInplaceVersusScratchWhenRequested() throws {
        guard ProcessInfo.processInfo.environment["PHOTONS_BENCH"] == "1" else {
            throw XCTSkip("set PHOTONS_BENCH=1 to run the 751 timing panel")
        }
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        let size = ImageSize(width: 2560, height: 1600)
        let graph = try RenderGraph(input: RenderInput(image: picture(size.width, size.height),
                                                       identity: "opt751-bench"))

        func best(_ doc: EditModel, legacyScratch: Bool) throws -> Double {
            var o = RenderOptions(scale: 1, useCache: false, wantsPixels: false)
            o.healLegacyScratchApply = legacyScratch
            _ = try graph.render(doc, options: o)
            var ms = Double.infinity
            for _ in 0..<7 {
                let t0 = DispatchTime.now().uptimeNanoseconds
                _ = try graph.render(doc, options: o)
                ms = min(ms, Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
            }
            return ms
        }

        for n in [1, 3, 8] {
            var doc = EditModel.neutral
            doc.healSpots = spots(n)
            let scratch = try best(doc, legacyScratch: true)
            let inplace = try best(doc, legacyScratch: false)
            print(String(format: "opt751 bench n=%d: inplace %.2f ms vs scratch %.2f ms",
                         n, inplace, scratch))
            XCTAssertLessThanOrEqual(inplace, scratch * 1.05,
                                     "n=\(n): in-place must not be slower than scratch+blit")
        }
    }
}
