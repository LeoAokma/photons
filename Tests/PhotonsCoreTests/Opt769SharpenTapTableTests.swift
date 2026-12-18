import XCTest
import Metal
import CryptoKit
@testable import PhotonsCore

/// 769 — S3.10's horizontal/vertical Gaussian blur weights are built once per threadgroup and read
/// from threadgroup memory instead of recomputing `exp` for every pixel and every tap.
///
/// The table is a pure lookup of the same `s3_10_tap(float(i), sW/sF)` values, so the whole frame
/// must stay **bit for bit** identical. The hashes below were taken on the lane HEAD *before* the
/// table was introduced, covering both Gaussian branches (`σ ≥ 0.125` and `σ < 0.125`), `detail = 0`,
/// non-threadgroup-multiple dimensions, and the `kW = 12` table ceiling via a direct kernel probe.
final class Opt769SharpenTapTableTests: XCTestCase {

    private struct ProbeSharpenParams {
        var a: SIMD4<Float>
        var b: SIMD4<Int32>
        var c: SIMD4<Int32>
        var d: SIMD4<Int32>
        var e: SIMD4<Float>
        var f: SIMD4<Float>
    }

    // MARK: - fixtures

    /// 203 × 157: neither dimension is a multiple of the 32 × 8 vertical tile or of a typical GPU
    /// threadgroup, and at scale 1 `σ_plane = radius / 2`.
    private func syntheticCanvas(width: Int = 203, height: Int = 157) -> LinearImage {
        var state: UInt64 = 0x7690_2545_F491_4F6C
        func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double((state >> 33) % 10_000) / 10_000.0
        }
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                var v = ((x / 2) + (y / 3)) % 2 == 0 ? 0.06 : 0.50
                if x % 29 < 5 { v = 0.78 }
                if y % 37 < 3 { v = 0.03 }
                if x > width * 2 / 3 && y > height / 2 {
                    v = 0.10 + 0.55 * Double(x - width * 2 / 3) / Double(max(1, width / 3))
                }
                v = min(max(v + (next() - 0.5) * 0.06, 0.0), 0.95)
                let i = (y * width + x) * 4
                rgba[i] = Float16(v)
                rgba[i + 1] = Float16(min(max(v * 0.88 + 0.01, 0.0), 1.0))
                rgba[i + 2] = Float16(min(max(v * 0.72 + 0.02, 0.0), 1.0))
                rgba[i + 3] = 1
            }
        }
        return LinearImage(width: width, height: height, rgba: rgba,
                           colorSpace: "extendedLinearSRGB", decoderVersion: "synthetic")
    }

    private func render(_ graph: RenderGraph, _ edit: EditModel, scale: Double) throws -> DisplayImage {
        let options = RenderOptions(scale: scale, display: DisplayOptions(headroom: 1),
                                    useCache: false, wantsPixels: true)
        let result = try graph.render(edit, options: options)
        if let t = result.output { graph.recycle(output: t) }
        return try XCTUnwrap(result.display)
    }

    // MARK: - 1. whole-frame bit-exact hashes through the shipped graph

    /// Pre-769 hashes (lane HEAD before the table change). Every one of these renders the same
    /// synthetic canvas through the shipped graph, with cases covering:
    ///   · σ ≥ 0.125 (radius 2.0 at S = 1 → sW = 1.0, sF = 0.5)
    ///   · σ < 0.125 on both planes (radius 0.5 at S = 0.198 → sW = 0.099, sF = 0.0495)
    ///   · detail = 0 (fine band off in the apply blend)
    ///   · the largest graph-reachable kernel at a non-multiple scale/canvas (radius 3.0, S = 0.7)
    func testGraphOutputMatchesPreOpt769Hashes() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        let graph = try RenderGraph(input: RenderInput(image: syntheticCanvas(),
                                                       identity: "opt769-tap-table"))
        let cases: [(name: String, group: SharpenGroup, scale: Double, expected: String)] = [
            ("sigma>=0.125",
             SharpenGroup(amount: 80, radius: 2.0, detail: 25, masking: 0),
             1.0, "84e3afe5cb32ad2aa7585f42222fdb698768e1da99151a67dfc1d89d8d4c6047"),
            ("sigma<0.125",
             SharpenGroup(amount: 120, radius: 0.5, detail: 60, masking: 40),
             0.198, "8a77c9442b63b727f77efcf19692881e51a558ab7019d11b9dcfedae2cbbcb1e"),
            ("detail=0",
             SharpenGroup(amount: 100, radius: 3.0, detail: 0, masking: 25),
             1.0, "ea1b2c64d5e2f625f3b70c3bc547741db05040f029d2e7d468671f565d56e4cc"),
            ("non-multiple/max-kW-graph",
             SharpenGroup(amount: 150, radius: 3.0, detail: 100, masking: 50),
             0.7, "1670cfc7fc737985cd0d87c0e1f54f6329d622733c023a7cd710b06d915406ba"),
        ]
        for c in cases {
            var edit = EditModel.neutral
            edit.sharpen = c.group
            let display = try render(graph, edit, scale: c.scale)
            let hash = display.sha256()
            print("Opt769 · \(c.name) · \(display.width)x\(display.height) · sha256=\(hash)")
            XCTAssertEqual(hash, c.expected, "\(c.name): 逐位金值漂移")
        }
    }

    // MARK: - 2. kW = 12 table ceiling through a direct kernel probe

    /// Public `RenderGraph` clamps tour σ so `kW ≤ 6`; the kernel's own clamp allows 12. This probe
    /// feeds `s3_10_sharpen_blur_h` and `_blur_v` directly with `radius = 11.0, stride = 1` so both
    /// `kW` and `kF` hit 12 and every table entry `wWTab[0...24]`/`wFTab[0...24]` is used.
    func testKW12DirectKernelMatchesPreOpt769Hash() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let w = 53, h = 37
        XCTAssertEqual(MemoryLayout<ProbeSharpenParams>.stride, 96)
        let library = KernelLibrary(device: device)

        func texture() throws -> MTLTexture {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                                                                width: w, height: h,
                                                                mipmapped: false)
            desc.usage = [.shaderRead, .shaderWrite]
            desc.storageMode = .shared
            return try XCTUnwrap(device.makeTexture(descriptor: desc))
        }
        let lum = try texture(), hWide = try texture(), hFine = try texture()
        let wide = try texture(), fine = try texture()

        var rgba = [Float16](repeating: 0, count: w * h * 4)
        var state: UInt64 = 0x7690_ABCD_1234_5678
        for y in 0..<h {
            for x in 0..<w {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                let u = Double((state >> 33) % 16_384) / 16_383.0
                let base = ((x / 3) + (y / 2)) % 2 == 0 ? 0.08 : 0.52
                let v = Float16(min(max(base + (u - 0.5) * 0.12, 0.0), 1.0))
                let i = (y * w + x) * 4
                rgba[i] = v
                rgba[i + 1] = Float16(min(max(Double(v) * 0.9, 0.0), 1.0))
                rgba[i + 2] = Float16(min(max(Double(v) * 0.75, 0.0), 1.0))
                rgba[i + 3] = 1
            }
        }
        rgba.withUnsafeBytes { raw in
            lum.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0,
                        withBytes: raw.baseAddress!, bytesPerRow: w * 8)
        }

        var p = ProbeSharpenParams(
            a: SIMD4(1.0, 11.0, 0.5, 0.5),
            b: SIMD4(Int32(w), Int32(h), 4, 1),
            c: SIMD4(Int32((w + 3) / 4), Int32((h + 3) / 4), 0, 0),
            d: SIMD4(Int32(w), Int32(h), 1, 0),
            e: SIMD4(0.2126, 0.7152, 0.0722, 0.01),
            f: SIMD4(0.04, 8, 4.0, 0))

        guard let cb = device.makeCommandQueue()?.makeCommandBuffer() else {
            throw XCTSkip("no command queue")
        }
        let blurH = try library.pipeline(file: "s3_10_sharpen",
                                         function: "s3_10_sharpen_blur_h")
        do {
            let e = try XCTUnwrap(cb.makeComputeCommandEncoder())
            e.setComputePipelineState(blurH)
            e.setTexture(lum, index: 0)
            e.setTexture(hWide, index: 1)
            e.setTexture(hFine, index: 2)
            e.setBytes(&p, length: MemoryLayout<ProbeSharpenParams>.stride, index: 0)
            let tw = blurH.threadExecutionWidth
            let th = max(1, blurH.maxTotalThreadsPerThreadgroup / tw)
            e.dispatchThreadgroups(
                MTLSize(width: (w + tw - 1) / tw, height: (h + th - 1) / th, depth: 1),
                threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
            e.endEncoding()
        }
        let blurV = try library.pipeline(file: "s3_10_sharpen",
                                         function: "s3_10_sharpen_blur_v")
        do {
            let e = try XCTUnwrap(cb.makeComputeCommandEncoder())
            e.setComputePipelineState(blurV)
            e.setTexture(hWide, index: 0)
            e.setTexture(hFine, index: 1)
            e.setTexture(wide, index: 2)
            e.setTexture(fine, index: 3)
            e.setBytes(&p, length: MemoryLayout<ProbeSharpenParams>.stride, index: 0)
            e.dispatchThreadgroups(
                MTLSize(width: (w + 31) / 32, height: (h + 7) / 8, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 32, height: 8, depth: 1))
            e.endEncoding()
        }
        cb.commit()
        cb.waitUntilCompleted()
        XCTAssertNil(cb.error, "direct blur probe failed: \(String(describing: cb.error))")

        func readback(_ t: MTLTexture) -> [Float16] {
            var raw = [Float16](repeating: 0, count: w * h * 4)
            raw.withUnsafeMutableBytes { buf in
                t.getBytes(buf.baseAddress!, bytesPerRow: w * 8,
                           from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            }
            return raw
        }
        var data = Data()
        for t in [wide, fine] {
            for v in readback(t) {
                var bits = v.bitPattern.littleEndian
                withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
            }
        }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        print("Opt769 · kW=12 direct blur_h+blur_v · \(w)x\(h) · sha256=\(hash)")
        XCTAssertEqual(hash, "426619dfb177462f30190903d2c1999dbe9e77212d62b44e1a1ce0697973a34b",
                       "kW=12 直连 kernel 的逐位金值漂移")
    }

    // MARK: - 3. PHOTONS_BENCH=1 timing panel

    /// Four-point-one megapixels, Sharpe amount 100 / radius 2.0, whole-frame GPU milliseconds off
    /// vs on. The milliseconds are printed, not asserted (they are wall/GPU time on a shared box).
    func testBenchmarkSharpenAtFourMegapixels() throws {
        guard ProcessInfo.processInfo.environment["PHOTONS_BENCH"] == "1" else {
            throw XCTSkip("PHOTONS_BENCH=1 not set")
        }
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        let w = 1500, h = 2731
        var rgba = [Float16](repeating: 0, count: w * h * 4)
        let v = Float16(0.18)
        for i in stride(from: 0, to: rgba.count, by: 4) {
            rgba[i] = v; rgba[i + 1] = v; rgba[i + 2] = v; rgba[i + 3] = 1
        }
        let image = LinearImage(width: w, height: h, rgba: rgba,
                                colorSpace: "extendedLinearSRGB", decoderVersion: "synthetic")
        let graph = try RenderGraph(input: RenderInput(image: image, identity: "opt769-bench"))
        var off = EditModel.neutral
        off.sharpen = SharpenGroup(amount: 0)
        var on = EditModel.neutral
        on.sharpen = SharpenGroup(amount: 100, radius: 2.0, detail: 25, masking: 0)

        func traced(_ edit: EditModel) throws -> RenderTrace {
            let options = RenderOptions(scale: 1, display: DisplayOptions(headroom: 1),
                                        useCache: false, wantsPixels: false)
            let result = try graph.render(edit, options: options)
            if let t = result.output { graph.recycle(output: t) }
            return result.trace
        }

        _ = try traced(off)
        _ = try traced(on)

        var offMs: [Double] = []
        var onMs: [Double] = []
        var marginal: [Double] = []
        for round in 0..<5 {
            let a: RenderTrace, b: RenderTrace
            if round % 2 == 0 {
                a = try traced(off); b = try traced(on)
            } else {
                b = try traced(on); a = try traced(off)
            }
            offMs.append(a.gpuMilliseconds)
            onMs.append(b.gpuMilliseconds)
            marginal.append(b.gpuMilliseconds - a.gpuMilliseconds)
        }
        let offMedian = offMs.sorted()[offMs.count / 2]
        let onMedian = onMs.sorted()[onMs.count / 2]
        let marginalMedian = marginal.sorted()[marginal.count / 2]
        print(String(format: "Opt769 bench %dx%d radius=2.0 off=%.3f ms on=%.3f ms marginal=%+.3f ms (off=%@ on=%@)",
                     w, h, offMedian, onMedian, marginalMedian,
                     offMs.map { String(format: "%.2f", $0) }.joined(separator: ","),
                     onMs.map { String(format: "%.2f", $0) }.joined(separator: ",")))
        let trace = try traced(on)
        XCTAssertTrue(trace.executed.contains(.sharpen))
    }
}
