import XCTest
import CoreImage
import Foundation
@testable import PhotonsCore

/// 773 — `LinearPixels.displaySDR` / `toneMapped`: row-parallel OETF and peak scan, uninitialized
/// OETF output, no-copy `Data(bytesNoCopy:)`, reused `CIContext`.
///
/// The old serial implementations are kept here as byte-level references. Every pinned hash was
/// recorded on the lane HEAD before `RenderGraph.swift` changed.
final class Opt773DisplaySDRTests: XCTestCase {

    // MARK: - old serial reference implementation

    private static let oldSrgbHalfTable: [UInt16] = {
        var table = [UInt16](repeating: 0, count: 1 << 16)
        for bits in 0..<(1 << 16) {
            let v = Float(Float16(bitPattern: UInt16(bits)))
            let clamped = Swift.min(Swift.max(v, 0), 1)
            let encoded: Float
            if clamped <= 0.0031308 {
                encoded = 12.92 * clamped
            } else {
                encoded = 1.055 * powf(clamped, 1.0 / 2.4) - 0.055
            }
            table[bits] = Float16(encoded).bitPattern
        }
        return table
    }()

    private func oldToneMapped(_ rgba: [Float16], width: Int, height: Int,
                               primaries: OutputPrimaries, map: SDRToneMap) -> [Float16]? {
        guard #available(macOS 15.0, *) else { return nil }

        var peak: Float = 0
        rgba.withUnsafeBufferPointer { src in
            var i = 0
            while i < src.count {
                peak = Swift.max(peak, Swift.max(Float(src[i]),
                                                 Swift.max(Float(src[i + 1]), Float(src[i + 2]))))
                i += 4
            }
        }
        guard peak >= 1.05,
              let space = LinearPixels.extendedLinearColorSpace(for: primaries) else { return nil }

        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue
                                | CGBitmapInfo.floatComponents.rawValue
                                | CGBitmapInfo.byteOrder16Little.rawValue)
        let data = rgba.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 16,
                                  bitsPerPixel: 64, bytesPerRow: width * 8, space: space,
                                  bitmapInfo: info, provider: provider, decode: nil,
                                  shouldInterpolate: false, intent: .defaultIntent) else {
            return nil
        }
        let context = CIContext(options: [.workingColorSpace: space])
        let input = CIImage(cgImage: image)

        var sampledPeak = peak
        let ratio = CGFloat(map.measurementRatio)
        if ratio > 1.0001 {
            let scaled = input.transformed(by: CGAffineTransform(scaleX: 1 / ratio,
                                                                y: 1 / ratio))
            let area = CIFilter.areaMaximum()
            area.inputImage = scaled
            area.extent = scaled.extent
            if let maximum = area.outputImage {
                var pixel = [Float](repeating: 0, count: 4)
                context.render(maximum, toBitmap: &pixel,
                               rowBytes: 4 * MemoryLayout<Float>.size,
                               bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                               format: .RGBAf, colorSpace: nil)
                sampledPeak = Swift.max(pixel[0], Swift.max(pixel[1], pixel[2]))
            }
        }
        if !(sampledPeak >= 1) { sampledPeak = 1 }
        let headroom = Swift.min(sampledPeak, map.maxHeadroom)
        guard headroom > 1.0001 else { return nil }

        let filter = CIFilter.toneMapHeadroom()
        filter.inputImage = input
        filter.sourceHeadroom = headroom
        filter.targetHeadroom = 1
        guard let output = filter.outputImage,
              let mapped = context.createCGImage(output, from: input.extent,
                                                 format: .RGBAh, colorSpace: space) else {
            return nil
        }
        var out = [Float16](repeating: 0, count: rgba.count)
        guard let bitmap = CGContext(data: &out, width: width, height: height,
                                     bitsPerComponent: 16, bytesPerRow: width * 8,
                                     space: space, bitmapInfo: info) else { return nil }
        bitmap.draw(mapped, in: CGRect(x: 0, y: 0, width: width, height: height))
        return out
    }

    private func oldDisplaySDR(_ pixels: LinearPixels, bitDepth: Int,
                               toneMap: SDRToneMap?) -> DisplayImage {
        let source = toneMap.flatMap {
            oldToneMapped(pixels.rgba, width: pixels.width, height: pixels.height,
                          primaries: pixels.primaries, map: $0)
        } ?? pixels.rgba
        var out = [Float16](repeating: 0, count: source.count)
        let table = Self.oldSrgbHalfTable
        var i = 0
        while i < source.count {
            out[i] = Float16(bitPattern: table[Int(source[i].bitPattern)])
            out[i + 1] = Float16(bitPattern: table[Int(source[i + 1].bitPattern)])
            out[i + 2] = Float16(bitPattern: table[Int(source[i + 2].bitPattern)])
            out[i + 3] = source[i + 3]
            i += 4
        }
        return DisplayImage(width: pixels.width, height: pixels.height, rgba: out,
                             primaries: pixels.primaries, bitDepth: bitDepth, linear: pixels)
    }

    // MARK: - fixtures

    /// Mixed SDR/HDR palette with negatives, zero, >1 highlights and varied alpha, arranged so every
    /// channel sees every value class.
    private func mixedFixture(width: Int, height: Int) -> LinearPixels {
        let palette: [Float16] = [0, -0.5, 0.0001, 0.003, 0.18, 0.5, 0.999, 1,
                                  1.04, 1.2, 2, 4.41, 8, -1.5, 0.75, 0.04045]
        let alphas: [Float16] = [0, 0.25, 0.5, 1, 1.5, -0.25, 0.75, 0.999]
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let o = (y * width + x) * 4
                rgba[o] = palette[(x * 7 + y * 11) % palette.count]
                rgba[o + 1] = palette[(x * 3 + y * 5 + 2) % palette.count]
                rgba[o + 2] = palette[(x * 13 + y * 17 + 4) % palette.count]
                rgba[o + 3] = alphas[(x + y) % alphas.count]
            }
        }
        return LinearPixels(width: width, height: height, rgba: rgba, primaries: .sRGB)
    }

    /// CI fixture: a broad HDR region (first fifth, 2…3) so the default `-r 3` still measures a
    /// `> 1.05` peak, plus a higher 4.41 sample in the **last** row (so skipping that row in the
    /// peak scan changes the headroom), a negative sample and varied alpha.
    private func hdrFixture(width: Int, height: Int) -> LinearPixels {
        let n = width * height
        let hdrCount = Swift.max(1, n / 5)
        var rgba = [Float16](repeating: 0, count: n * 4)
        for y in 0..<height {
            for x in 0..<width {
                let idx = y * width + x
                let o = idx * 4
                let v: Float
                if idx < hdrCount {
                    v = 2.0 + 1.0 * Float(idx) / Float(Swift.max(1, hdrCount - 1))
                } else {
                    v = 0.02 + 0.98 * Float(idx - hdrCount) / Float(Swift.max(1, n - hdrCount))
                }
                rgba[o] = Float16(v)
                rgba[o + 1] = Float16(v)
                rgba[o + 2] = Float16(v)
                rgba[o + 3] = Float16([0, 0.5, 1, 1.5][(x + y) % 4])
            }
        }
        if n > hdrCount {
            let negative = hdrCount * 4
            rgba[negative] = Float16(-0.25)
        }
        let last = (n - 1) * 4
        rgba[last] = Float16(4.41)
        rgba[last + 1] = Float16(2.0)
        rgba[last + 2] = Float16(0.5)
        rgba[last + 3] = Float16(0.75)
        return LinearPixels(width: width, height: height, rgba: rgba, primaries: .sRGB)
    }

    private func rawFixture(exposureEV: Float = 0) throws -> LinearPixels? {
        let candidates = [
            ProcessInfo.processInfo.environment["PHOTONS_TEST_RAW"],
            NSString(string: "~/Desktop/test/L1030433.dng").expandingTildeInPath,
        ].compactMap { $0 }
        guard let path = candidates.first(where: { FileManager.default.fileExists(atPath: $0) })
        else { return nil }
        let frame = try RAWDecoder().decode(URL(fileURLWithPath: path),
                                            options: DecodeOptions(exposureEV: exposureEV,
                                                                   scale: 0.05))
        return LinearPixels(width: frame.width, height: frame.height, rgba: frame.rgba,
                            primaries: .sRGB)
    }

    // MARK: - 1. hard clamp equals the old serial path

    func testHardClampMatchesSerialReferenceOnOddAndSmallSizes() {
        for (w, h) in [(17, 5), (33, 9), (64, 3), (65, 17), (128, 64)] {
            let pixels = mixedFixture(width: w, height: h)
            let actual = pixels.displaySDR(bitDepth: 8)
            let expected = oldDisplaySDR(pixels, bitDepth: 8, toneMap: nil)
            XCTAssertEqual(actual.rgba.count, expected.rgba.count, "\(w)x\(h) count")
            XCTAssertEqual(actual.rgba.map(\.bitPattern),
                           expected.rgba.map(\.bitPattern),
                           "\(w)x\(h): OETF 输出必须与旧串行路径逐位相同")
            XCTAssertEqual(actual.sha256(), expected.sha256(), "\(w)x\(h) sha256")
            XCTAssertEqual(actual.linear?.rgba.map(\.bitPattern),
                           pixels.rgba.map(\.bitPattern), "\(w)x\(h): linear 应保持输入")
        }
    }

    // MARK: - 2. global tone map equals the old serial + Data(buffer:) reference

    func testGlobalToneMapMatchesPre773Reference() throws {
        if #unavailable(macOS 15.0) {
            throw XCTSkip("CIToneMapHeadroom is macOS 15+")
        }
        for (w, h) in [(33, 9), (64, 16), (128, 64)] {
            let pixels = hdrFixture(width: w, height: h)
            let actual = pixels.displaySDR(bitDepth: 8, toneMap: .global)
            let expected = oldDisplaySDR(pixels, bitDepth: 8, toneMap: .global)
            print("Opt773 global \(w)x\(h) sha256=\(actual.sha256())")
            XCTAssertNotEqual(actual.sha256(), pixels.displaySDR(bitDepth: 8).sha256(),
                              "\(w)x\(h): fixture 必须真正进入 CI tone map 路径")
            XCTAssertEqual(actual.rgba.map(\.bitPattern),
                           expected.rgba.map(\.bitPattern),
                           "\(w)x\(h): .global 输出必须与旧串行 peak + Data(buffer:) 参考逐位相同")
            XCTAssertEqual(actual.sha256(), expected.sha256(), "\(w)x\(h) sha256")
        }
    }

    // MARK: - 3. pinned pre-773 hashes (recorded on lane HEAD before the change)

    func testPinnedPre773Hashes() throws {
        let hardPixels = mixedFixture(width: 33, height: 9)
        let hardHash = hardPixels.displaySDR(bitDepth: 8).sha256()
        print("Opt773 pinned hard sha256=\(hardHash)")
        XCTAssertEqual(hardHash, "c1c22f9a30c235d4c44442e0fad43a1d192eeffbf042553daf69ffea7e1a9051",
                       "toneMap:nil 的冻结 sha256 变了")

        if #available(macOS 15.0, *) {
            let globalPixels = hdrFixture(width: 64, height: 16)
            let globalHash = globalPixels.displaySDR(bitDepth: 8, toneMap: .global).sha256()
            print("Opt773 pinned global sha256=\(globalHash)")
            XCTAssertEqual(globalHash, "154fd540da1310b40ad5645808b1b56420ba7262c60087accdc6d9940be4c3ec",
                           ".global 的冻结 sha256 变了")
        }

        if let raw = try rawFixture() {
            let rawHard = raw.displaySDR(bitDepth: 8).sha256()
            let rawGlobal = raw.displaySDR(bitDepth: 8, toneMap: .global).sha256()
            print("Opt773 RAW \(raw.width)x\(raw.height) hard sha256=\(rawHard) global sha256=\(rawGlobal)")
            XCTAssertEqual(rawHard, "c1b24ea65af7d92d01b3caebc4d4d38e837cd987c84f2755cdca0fc6378cff10",
                           "RAW toneMap:nil 冻结 sha256 变了")
            XCTAssertEqual(rawGlobal, "c1b24ea65af7d92d01b3caebc4d4d38e837cd987c84f2755cdca0fc6378cff10",
                           "RAW .global 冻结 sha256 变了")

            // +2 EV gives the real RAW frame a >1.05 peak so `.global` exercises the CI path.
            if let boosted = try rawFixture(exposureEV: 2.0) {
                let boostedHard = boosted.displaySDR(bitDepth: 8).sha256()
                let boostedGlobal = boosted.displaySDR(bitDepth: 8, toneMap: .global).sha256()
                print("Opt773 RAW+2EV \(boosted.width)x\(boosted.height) hard sha256=\(boostedHard) global sha256=\(boostedGlobal)")
                XCTAssertEqual(boostedHard, "a3e1ced18a6837573d267d47a9da9fc15447b396569bca757ede63f6e2859741",
                               "RAW+2EV toneMap:nil 冻结 sha256 变了")
                XCTAssertEqual(boostedGlobal, "5284403fec7885aaf917445076c47a00563be0d273dca065bb07a9773107bfbe",
                               "RAW+2EV .global 冻结 sha256 变了")
            }
        } else {
            throw XCTSkip("no RAW fixture; set PHOTONS_TEST_RAW")
        }
    }

    // MARK: - 4. concurrent calls sharing the cached CIContext are deterministic

    func testConcurrentGlobalCallsShareCIContextSafely() throws {
        if #unavailable(macOS 15.0) {
            throw XCTSkip("CIToneMapHeadroom is macOS 15+")
        }
        let pixels = hdrFixture(width: 64, height: 16)
        let expected = pixels.displaySDR(bitDepth: 8, toneMap: .global).sha256()
        let lock = NSLock()
        var hashes: [String] = []
        let group = DispatchGroup()
        for q in 0..<4 {
            let queue = DispatchQueue(label: "opt773.ci.\(q)", qos: .userInitiated)
            group.enter()
            queue.async {
                let h = pixels.displaySDR(bitDepth: 8, toneMap: .global).sha256()
                lock.lock()
                hashes.append(h)
                lock.unlock()
                group.leave()
            }
        }
        let waited = group.wait(timeout: .now() + 30)
        XCTAssertEqual(waited, .success, "4 条并发队列必须在 30 s 内完成")
        XCTAssertEqual(hashes.count, 4)
        for h in hashes {
            XCTAssertEqual(h, expected, "共享 CIContext 的并发输出必须一致")
        }
    }

    // MARK: - 5. PHOTONS_BENCH=1 timing gate (old serial OETF vs new row-parallel OETF)

    func testBenchmarkParallelOETFBeatsSerial() throws {
        guard ProcessInfo.processInfo.environment["PHOTONS_BENCH"] == "1" else {
            throw XCTSkip("set PHOTONS_BENCH=1 to run the 773 timing panel")
        }
        let w = 1200, h = 800
        let pixels = mixedFixture(width: w, height: h)
        // Warm both implementations (table install + thread pool).
        _ = pixels.displaySDR(bitDepth: 8)
        _ = oldDisplaySDR(pixels, bitDepth: 8, toneMap: nil)

        let rounds = 7
        var oldTimes: [Double] = []
        var newTimes: [Double] = []
        for round in 0..<rounds {
            if round % 2 == 0 {
                let t0 = DispatchTime.now().uptimeNanoseconds
                let old = oldDisplaySDR(pixels, bitDepth: 8, toneMap: nil)
                oldTimes.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
                let t1 = DispatchTime.now().uptimeNanoseconds
                let new = pixels.displaySDR(bitDepth: 8)
                newTimes.append(Double(DispatchTime.now().uptimeNanoseconds - t1) / 1e6)
                XCTAssertEqual(new.sha256(), old.sha256())
            } else {
                let t1 = DispatchTime.now().uptimeNanoseconds
                let new = pixels.displaySDR(bitDepth: 8)
                newTimes.append(Double(DispatchTime.now().uptimeNanoseconds - t1) / 1e6)
                let t0 = DispatchTime.now().uptimeNanoseconds
                let old = oldDisplaySDR(pixels, bitDepth: 8, toneMap: nil)
                oldTimes.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
                XCTAssertEqual(new.sha256(), old.sha256())
            }
        }
        let oldMedian = oldTimes.sorted()[rounds / 2]
        let newMedian = newTimes.sorted()[rounds / 2]
        let oldMsPerMpx = oldMedian / (Double(w * h) / 1_000_000)
        let newMsPerMpx = newMedian / (Double(w * h) / 1_000_000)
        print(String(format: "Opt773 bench OETF %dx%d: old %.2f ms, new %.2f ms (%.2fx)",
                     w, h, oldMedian, newMedian, oldMedian / newMedian))
        print(String(format: "Opt773 bench OETF 60 Mpx estimate: old %.1f ms, new %.1f ms",
                     oldMsPerMpx * 60, newMsPerMpx * 60))
        XCTAssertLessThan(newMedian, oldMedian, "行并行 OETF 不得慢于旧串行实现")
    }
}
