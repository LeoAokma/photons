import XCTest
import Foundation
import CryptoKit
import PhotonsCore
@testable import PhotonsExport

/// 766 — output sharpening reuses one `src`/`tmp` pair across the display-referred and linear
/// halves and refills the linear source per row in parallel. Everything here compares the new
/// implementation bit for bit against the pre-766 reference (kept verbatim below).
final class Opt766SharpenReuseTests: XCTestCase {

    private var benchmarks: Bool {
        ProcessInfo.processInfo.environment["PHOTONS_BENCH"] == "1"
    }

    // MARK: - pre-766 reference implementation (verbatim logic, separate allocations)

    private static func refGaussianKernel(sigma: Double) -> (kernel: [Double], support: Int) {
        let support = max(1, Int(ceil(3 * sigma)))
        var kernel = [Double](repeating: 0, count: 2 * support + 1)
        var wet = 0.0
        for d in -support...support {
            let v = exp(-0.5 * Double(d * d) / (sigma * sigma))
            kernel[d + support] = v
            wet += v
        }
        for i in kernel.indices { kernel[i] /= wet }
        return (kernel, support)
    }

    private static func refSeparableBlur(src: inout [Float], tmp: inout [Float],
                                         width w: Int, height h: Int,
                                         kernel: [Double], support: Int) {
        src.withUnsafeBufferPointer { srcBuf in
            tmp.withUnsafeMutableBufferPointer { tmpBuf in
                DispatchQueue.concurrentPerform(iterations: h) { y in
                    let row = y * w
                    for x in 0..<w {
                        var r = 0.0, g = 0.0, b = 0.0
                        for k in -support...support {
                            let sx = min(max(x + k, 0), w - 1)
                            let t = (row + sx) * 3
                            let weight = kernel[k + support]
                            r += Double(srcBuf[t]) * weight
                            g += Double(srcBuf[t + 1]) * weight
                            b += Double(srcBuf[t + 2]) * weight
                        }
                        let t = (row + x) * 3
                        tmpBuf[t] = Float(r)
                        tmpBuf[t + 1] = Float(g)
                        tmpBuf[t + 2] = Float(b)
                    }
                }
            }
        }
        tmp.withUnsafeBufferPointer { tmpBuf in
            src.withUnsafeMutableBufferPointer { srcBuf in
                DispatchQueue.concurrentPerform(iterations: h) { y in
                    let row = y * w
                    for x in 0..<w {
                        var r = 0.0, g = 0.0, b = 0.0
                        for k in -support...support {
                            let sy = min(max(y + k, 0), h - 1)
                            let t = (sy * w + x) * 3
                            let weight = kernel[k + support]
                            r += Double(tmpBuf[t]) * weight
                            g += Double(tmpBuf[t + 1]) * weight
                            b += Double(tmpBuf[t + 2]) * weight
                        }
                        let t = (row + x) * 3
                        srcBuf[t] = Float(r)
                        srcBuf[t + 1] = Float(g)
                        srcBuf[t + 2] = Float(b)
                    }
                }
            }
        }
    }

    private static func refClip(_ v: Double) -> Float16 {
        Float16(min(max(v, 0), 1))
    }

    private static func refClipLinear(_ v: Double) -> Float16 {
        Float16(max(v, 0))
    }

    private static func refSharpenLinear(_ linear: LinearPixels, width w: Int, height h: Int,
                                         kernel: [Double], support: Int,
                                         gain: Double, masking: Double,
                                         threshold: Double) -> LinearPixels {
        let pixelCount = w * h
        let rgba = linear.rgba
        var src = [Float](repeating: 0, count: pixelCount * 3)
        var tmp = [Float](repeating: 0, count: pixelCount * 3)
        for i in 0..<pixelCount {
            let o = i * 4
            let t = i * 3
            src[t] = Float(rgba[o])
            src[t + 1] = Float(rgba[o + 1])
            src[t + 2] = Float(rgba[o + 2])
        }
        refSeparableBlur(src: &src, tmp: &tmp, width: w, height: h,
                         kernel: kernel, support: support)
        var out = [Float16](repeating: 0, count: pixelCount * 4)
        rgba.withUnsafeBufferPointer { rgbaBuf in
            src.withUnsafeBufferPointer { srcBuf in
                out.withUnsafeMutableBufferPointer { outBuf in
                    DispatchQueue.concurrentPerform(iterations: h) { y in
                        let row = y * w
                        for x in 0..<w {
                            let i = row + x
                            let o = i * 4
                            let t = i * 3
                            let pr = Double(rgbaBuf[o]), pg = Double(rgbaBuf[o + 1]), pb = Double(rgbaBuf[o + 2])
                            let br = Double(srcBuf[t]), bg = Double(srcBuf[t + 1]), bb = Double(srcBuf[t + 2])
                            var weight = 1.0
                            if masking > 0 {
                                let mean = (pr + pg + pb) / 3
                                let meanBlurred = (br + bg + bb) / 3
                                weight = min(1.0, max(0.0, abs(mean - meanBlurred) / threshold))
                            }
                            let k = gain * weight
                            outBuf[o] = refClipLinear(pr + k * (pr - br))
                            outBuf[o + 1] = refClipLinear(pg + k * (pg - bg))
                            outBuf[o + 2] = refClipLinear(pb + k * (pb - bb))
                            outBuf[o + 3] = rgbaBuf[o + 3]
                        }
                    }
                }
            }
        }
        return LinearPixels(width: w, height: h, rgba: out, primaries: linear.primaries)
    }

    /// Pre-766 `ExportSharpening.apply` kept as the reference: separate `src`/`tmp` per half and
    /// a serial linear prefill.
    private static func referenceApply(_ image: DisplayImage,
                                       _ sharpening: OutputSharpening) -> DisplayImage {
        let amount = min(max(sharpening.amount, ExportSharpening.amountRange.lowerBound),
                         ExportSharpening.amountRange.upperBound)
        guard amount > 0 else { return image }
        let w = image.width, h = image.height
        guard w > 0, h > 0, image.rgba.count == w * h * 4 else { return image }
        let radius = min(max(sharpening.radius, ExportSharpening.radiusRange.lowerBound),
                         ExportSharpening.radiusRange.upperBound)
        let masking = min(max(sharpening.masking, ExportSharpening.maskingRange.lowerBound),
                          ExportSharpening.maskingRange.upperBound)
        let (kernel, support) = refGaussianKernel(sigma: radius)
        let pixelCount = w * h
        var src = [Float](repeating: 0, count: pixelCount * 3)
        var tmp = [Float](repeating: 0, count: pixelCount * 3)
        let rgba = image.rgba
        src.withUnsafeMutableBufferPointer { srcBuf in
            DispatchQueue.concurrentPerform(iterations: h) { y in
                let row = y * w
                for x in 0..<w {
                    let i = row + x
                    let o = i * 4
                    let t = i * 3
                    srcBuf[t] = Float(rgba[o])
                    srcBuf[t + 1] = Float(rgba[o + 1])
                    srcBuf[t + 2] = Float(rgba[o + 2])
                }
            }
        }
        refSeparableBlur(src: &src, tmp: &tmp, width: w, height: h,
                         kernel: kernel, support: support)
        let gain = amount / 100
        let threshold = masking > 0 ? 0.02 + (masking / 100) * 0.30 : 0
        var out = [Float16](repeating: 0, count: pixelCount * 4)
        rgba.withUnsafeBufferPointer { rgbaBuf in
            src.withUnsafeBufferPointer { srcBuf in
                out.withUnsafeMutableBufferPointer { outBuf in
                    DispatchQueue.concurrentPerform(iterations: h) { y in
                        let row = y * w
                        for x in 0..<w {
                            let i = row + x
                            let o = i * 4
                            let t = i * 3
                            let pr = Double(rgbaBuf[o]), pg = Double(rgbaBuf[o + 1]), pb = Double(rgbaBuf[o + 2])
                            let br = Double(srcBuf[t]), bg = Double(srcBuf[t + 1]), bb = Double(srcBuf[t + 2])
                            var weight = 1.0
                            if masking > 0 {
                                let luma = 0.2126 * pr + 0.7152 * pg + 0.0722 * pb
                                let lumaBlurred = 0.2126 * br + 0.7152 * bg + 0.0722 * bb
                                weight = min(1.0, abs(luma - lumaBlurred) / threshold)
                            }
                            let k = gain * weight
                            outBuf[o] = refClip(pr + k * (pr - br))
                            outBuf[o + 1] = refClip(pg + k * (pg - bg))
                            outBuf[o + 2] = refClip(pb + k * (pb - bb))
                            outBuf[o + 3] = rgbaBuf[o + 3]
                        }
                    }
                }
            }
        }
        let sharpenedLinear: LinearPixels?
        if let linear = image.linear, linear.rgba.count == pixelCount * 4 {
            sharpenedLinear = refSharpenLinear(linear, width: w, height: h,
                                               kernel: kernel, support: support,
                                               gain: gain, masking: masking,
                                               threshold: threshold)
        } else {
            sharpenedLinear = image.linear
        }
        return DisplayImage(width: w, height: h, rgba: out,
                            primaries: image.primaries, bitDepth: image.bitDepth,
                            linear: sharpenedLinear)
    }

    // MARK: - fixtures / helpers

    private struct LCG {
        var state: UInt64
        mutating func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(UInt64(1) << 53)
        }
    }

    private func makeImage(width w: Int, height h: Int,
                           withLinear: Bool, seed: UInt64) -> DisplayImage {
        var rng = LCG(state: seed)
        var rgba = [Float16](repeating: 0, count: w * h * 4)
        var linearRGBA: [Float16]? = withLinear
            ? [Float16](repeating: 0, count: w * h * 4) : nil
        for y in 0..<h {
            for x in 0..<w {
                let o = (y * w + x) * 4
                let edge = x < w / 2 ? 0.2 : 0.8
                let ledge = x < w / 2 ? 0.5 : 2.0
                for c in 0..<3 {
                    let noise = (rng.next() - 0.5) * 0.12
                    rgba[o + c] = Float16(min(max(edge + noise, 0), 1))
                    if linearRGBA != nil {
                        let lnoise = (rng.next() - 0.5) * 0.3
                        linearRGBA?[o + c] = Float16(max(ledge + lnoise, 0))
                    }
                }
                rgba[o + 3] = Float16(0.6 + 0.4 * rng.next())
                if linearRGBA != nil {
                    linearRGBA?[o + 3] = Float16(0.6 + 0.4 * rng.next())
                }
            }
        }
        let companion = linearRGBA.map {
            LinearPixels(width: w, height: h, rgba: $0, primaries: .displayP3)
        }
        return DisplayImage(width: w, height: h, rgba: rgba,
                            primaries: .displayP3, bitDepth: 10, linear: companion)
    }

    private func assertBitEqual(_ a: [Float16], _ b: [Float16], _ label: String) {
        XCTAssertEqual(a.count, b.count, "\(label): count")
        guard a.count == b.count else { return }
        var mismatches = 0
        var firstIndex = -1
        for i in 0..<a.count where a[i].bitPattern != b[i].bitPattern {
            if firstIndex < 0 { firstIndex = i }
            mismatches += 1
        }
        XCTAssertEqual(mismatches, 0,
                       "\(label): \(mismatches) Float16 bit mismatches, first at \(firstIndex): "
                       + "new 0x\(String(a.indices.contains(firstIndex) ? a[firstIndex].bitPattern : 0, radix: 16)) "
                       + "old 0x\(String(b.indices.contains(firstIndex) ? b[firstIndex].bitPattern : 0, radix: 16))")
    }

    private func hashOutputs(_ image: DisplayImage) -> String {
        var hasher = SHA256()
        var header = "\(image.width)x\(image.height)|\(image.primaries.rawValue)|\(image.bitDepth)|"
        header += image.linear == nil ? "nil" : "linear"
        hasher.update(data: Data(header.utf8))
        image.rgba.withUnsafeBytes { raw in
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: raw.baseAddress, count: raw.count))
        }
        if let linear = image.linear {
            var lheader = "\(linear.width)x\(linear.height)|\(linear.primaries.rawValue)"
            hasher.update(data: Data(lheader.utf8))
            linear.rgba.withUnsafeBytes { raw in
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: raw.baseAddress, count: raw.count))
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 1. exhaustive synthetic bit-for-bit equivalence

    func testSyntheticMatrixBitIdenticalToPre766Reference() {
        let sizes = [(17, 9), (33, 21), (64, 48)]
        let amounts = [0.5, 1.0]
        let radii = [0.5, 1.5, 3.0]
        let maskings = [0.0, 50.0, 100.0]
        var cases = 0
        var linearCases = 0
        for (si, (w, h)) in sizes.enumerated() {
            for withLinear in [false, true] {
                let image = makeImage(width: w, height: h, withLinear: withLinear,
                                      seed: 0x7660_0000 + UInt64(si * 2 + (withLinear ? 1 : 0)))
                for amount in amounts {
                    for radius in radii {
                        for masking in maskings {
                            let sharpening = OutputSharpening(amount: amount, radius: radius,
                                                              masking: masking)
                            let expected = Self.referenceApply(image, sharpening)
                            let actual = ExportSharpening.apply(image, sharpening)
                            let label = "\(w)x\(h) linear=\(withLinear) amount=\(amount) "
                                + "radius=\(radius) masking=\(masking)"
                            assertBitEqual(actual.rgba, expected.rgba, "\(label) rgba")
                            if withLinear {
                                XCTAssertNotNil(actual.linear, "\(label): linear missing")
                                assertBitEqual(actual.linear!.rgba, expected.linear!.rgba,
                                               "\(label) linear")
                                XCTAssertEqual(actual.linear!.primaries, expected.linear!.primaries)
                                XCTAssertEqual(actual.linear!.width, expected.linear!.width)
                                XCTAssertEqual(actual.linear!.height, expected.linear!.height)
                                linearCases += 1
                            } else {
                                XCTAssertNil(actual.linear, "\(label): linear must stay nil")
                                XCTAssertNil(expected.linear)
                            }
                            XCTAssertEqual(actual.width, image.width)
                            XCTAssertEqual(actual.height, image.height)
                            XCTAssertEqual(actual.primaries, image.primaries)
                            XCTAssertEqual(actual.bitDepth, image.bitDepth)
                            cases += 1
                        }
                    }
                }
            }
        }
        print("Opt766 equivalence · \(cases) cases (\(linearCases) with linear), all Float16 bit-identical")
    }

    // MARK: - 2. mismatched linear companion passes through untouched

    func testMismatchedLinearCompanionPassesThrough() {
        let w = 17, h = 9
        let image = makeImage(width: w, height: h, withLinear: true, seed: 0x7660_FF)
        let badLinear = LinearPixels(width: 3, height: 3,
                                     rgba: [Float16](repeating: 0.5, count: 36),
                                     primaries: .rec2020)
        let withBad = image.withLinear(badLinear)
        let sharpening = OutputSharpening(amount: 80, radius: 1.5, masking: 25)
        let expected = Self.referenceApply(withBad, sharpening)
        let actual = ExportSharpening.apply(withBad, sharpening)
        assertBitEqual(actual.rgba, expected.rgba, "mismatch rgba")
        XCTAssertNotNil(actual.linear)
        assertBitEqual(actual.linear!.rgba, badLinear.rgba, "mismatch linear passthrough")
        XCTAssertEqual(actual.linear!.primaries, badLinear.primaries)
        XCTAssertEqual(actual.linear!.width, badLinear.width)
        XCTAssertEqual(actual.linear!.height, badLinear.height)
    }

    // MARK: - 3. real RAW small render: old vs new output hash identical

    private static func fixtureURL() throws -> URL {
        let candidates: [String] = [
            ProcessInfo.processInfo.environment["PHOTONS_TEST_RAW"],
            NSString(string: "~/Desktop/test/L1030433.dng").expandingTildeInPath as String,
            repoRoot.appendingPathComponent("Tests/Fixtures/hdr-bracket-a.dng").path,
        ].compactMap { $0 }
        for c in candidates where FileManager.default.isReadableFile(atPath: c) {
            return URL(fileURLWithPath: c)
        }
        throw XCTSkip("no RAW fixture; set PHOTONS_TEST_RAW")
    }

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    func testRealRAWSmallRenderMatchesReferenceHash() throws {
        let url = try Self.fixtureURL()
        let edit = EditModel.neutral
        let decoder = try RAWDecoder()
        let probe = try decoder.probe(url)
        let targetScale = 0.1
        let decodeScale = DecodeScaleLadder.rung(atLeast: targetScale)
        let inputs = edit.decodeInputs
        let decoded = try decoder.decode(url, options: DecodeOptions(
            decoderVersion: inputs.decoderVersion,
            decoderVersionPolicy: inputs.decoderVersionPolicy,
            decoderStoredVersion: inputs.decoderStoredVersion,
            decoderResolvedVersion: inputs.decoderResolvedVersion,
            scale: decodeScale,
            whiteBalance: inputs.whiteBalance,
            detail: inputs.detail))
        let identity = "opt766|\(url.lastPathComponent)|v\(decoded.decoderVersion)"
            + String(format: "|s%.4f", decodeScale)
        let graph = try RenderGraph(
            input: RenderInput(image: decoded, identity: identity, sourceURL: url,
                               whiteBalance: edit.decodeInputs.whiteBalance),
            textureRetention: .none)
        defer { graph.releaseAllTextures() }
        let renderScale = targetScale / Double(decodeScale)
        let sdrOptions = RenderOptions(
            canvas: nil, scale: renderScale,
            display: DisplayOptions(primaries: .sRGB, bitDepth: 16, headroom: 1),
            useCache: false, wantsPixels: true)
        let linearOptions = RenderOptions(
            canvas: nil, scale: renderScale,
            display: DisplayOptions(primaries: .sRGB, bitDepth: 16, headroom: 1,
                                    linearOutput: true),
            useCache: false, wantsPixels: true)
        guard let sdr = try graph.render(edit, options: sdrOptions).display else {
            throw BatchExportError.noPixels("opt766")
        }
        guard let lin = try graph.render(edit, options: linearOptions).display else {
            throw BatchExportError.noPixels("opt766")
        }
        let image = DisplayImage(width: sdr.width, height: sdr.height, rgba: sdr.rgba,
                                 primaries: sdr.primaries, bitDepth: 16,
                                 linear: LinearPixels(lin))
        let sharpening = OutputSharpening(amount: 80, radius: 1.2, masking: 15)
        let expected = Self.referenceApply(image, sharpening)
        let actual = ExportSharpening.apply(image, sharpening)
        let oldHash = hashOutputs(expected)
        let newHash = hashOutputs(actual)
        XCTAssertNotNil(actual.linear)
        assertBitEqual(actual.rgba, expected.rgba, "RAW rgba")
        assertBitEqual(actual.linear!.rgba, expected.linear!.rgba, "RAW linear")
        XCTAssertEqual(newHash, oldHash, "RAW output hash differs")
        print("Opt766 RAW \(image.width)x\(image.height) scale \(String(format: "%.4f", targetScale)) "
              + "· old sha \(oldHash.prefix(16)) new sha \(newHash.prefix(16))")
    }

    // MARK: - benchmark gate (PHOTONS_BENCH=1)

    private func timeMs(_ body: () -> Void) -> Double {
        let t0 = DispatchTime.now().uptimeNanoseconds
        body()
        let t1 = DispatchTime.now().uptimeNanoseconds
        return Double(t1 - t0) / 1_000_000
    }

    private func median(_ xs: [Double]) -> Double {
        let s = xs.sorted()
        return s[s.count / 2]
    }

    func testBenchmarkReuseVsReference() throws {
        guard benchmarks else {
            throw XCTSkip("PHOTONS_BENCH=1 not set")
        }
        let w = 1200, h = 900
        let image = makeImage(width: w, height: h, withLinear: true, seed: 0x7660_B00C)
        let sharpening = OutputSharpening(amount: 80, radius: 1.5, masking: 30)

        // Warm up both implementations.
        let warmOld = Self.referenceApply(image, sharpening)
        let warmNew = ExportSharpening.apply(image, sharpening)
        assertBitEqual(warmNew.rgba, warmOld.rgba, "bench rgba")
        assertBitEqual(warmNew.linear!.rgba, warmOld.linear!.rgba, "bench linear")

        var oldTimes: [Double] = []
        var newTimes: [Double] = []
        let rounds = 5
        for r in 0..<rounds {
            if r % 2 == 0 {
                let oldSample = timeMs { _ = Self.referenceApply(image, sharpening) }
                oldTimes.append(oldSample)
                let newSample = timeMs { _ = ExportSharpening.apply(image, sharpening) }
                newTimes.append(newSample)
            } else {
                let newSample = timeMs { _ = ExportSharpening.apply(image, sharpening) }
                newTimes.append(newSample)
                let oldSample = timeMs { _ = Self.referenceApply(image, sharpening) }
                oldTimes.append(oldSample)
            }
        }
        let oldMs = median(oldTimes)
        let newMs = median(newTimes)
        let floatStride = MemoryLayout<Float>.size
        let sixtyMpxBufferBytes = 60_300_000 * 3 * floatStride
        let savedBytes = 2 * sixtyMpxBufferBytes
        let sixtyMpxSavedGB = Double(savedBytes) / 1_000_000_000.0
        let speedup = oldMs / max(newMs, 0.0001)
        let line = String(format: "Opt766 bench %dx%d with linear: old %.2f ms, new %.2f ms, "
                          + "speedup %.2fx; src/tmp alloc pairs 2->1, at 60.3 Mpx saves ~%.2f GB "
                          + "temporary src/tmp allocation",
                          w, h, oldMs, newMs, speedup, sixtyMpxSavedGB)
        print(line)
    }
}
