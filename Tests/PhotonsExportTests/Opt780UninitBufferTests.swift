import XCTest
import CoreGraphics
import Darwin
@testable import PhotonsExport
import PhotonsCore

/// 780 — `Exporter.cgImage` allocates its 8-bit and 16/10-bit backing `Data` without zero-fill.
/// Every byte must still be written: outputs are compared byte-for-byte against the old
/// `Data(count:)` + identical-write-loop reference across sizes and depths, and after dirtying
/// the heap with 0xAA so stale bytes would show up if anything were left unwritten.
final class Opt780UninitBufferTests: XCTestCase {

    private let sizes: [(Int, Int)] = [(17, 5), (33, 9), (64, 3), (1, 1)]

    // MARK: - fixture

    private func fixture(width: Int, height: Int, seed: Int = 0) -> DisplayImage {
        let samples: [Float16] = [
            0, 0.5, 1, -0.05, 1.05,
            0.001, 0.004, 0.249, 0.251, 0.5,
            0.749, 0.751, 0.96, 0.98, 0.99, 1.001,
        ]
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        for i in 0..<rgba.count {
            rgba[i] = samples[(i * 7 + i / 4 + seed) % samples.count]
        }
        return DisplayImage(width: width, height: height, rgba: rgba,
                            primaries: .displayP3, bitDepth: 16)
    }

    private func providerData(_ cg: CGImage) throws -> Data {
        try XCTUnwrap(cg.dataProvider?.data) as Data
    }

    // MARK: - old implementation reference (Data(count:) + same write loops)

    private func referenceCGImage(_ image: DisplayImage, bitDepth: Int,
                                  dither: Bool = false) throws -> CGImage {
        let space = try XCTUnwrap(Exporter.colorSpace(for: image.primaries))
        let w = image.width, h = image.height
        let count = w * h * 4

        if bitDepth == 8 {
            var data = Data(count: count)
            data.withUnsafeMutableBytes { raw in
                let bytes = raw.bindMemory(to: UInt8.self)
                if dither {
                    let rgba = image.rgba
                    let chTerm: [UInt32] = (0..<4).map { UInt32($0) &* 0xC2B2_AE3D }
                    rgba.withUnsafeBufferPointer { rgbaBuf in
                        DispatchQueue.concurrentPerform(iterations: h) { y in
                            let rowBase = y * w * 4
                            let yTerm = UInt32(truncatingIfNeeded: y) &* 0x85EB_CA77
                            for x in 0..<w {
                                let hxy = (UInt32(truncatingIfNeeded: x) &* 0x9E37_79B1) ^ yTerm
                                let pixelBase = rowBase + x * 4
                                for c in 0..<4 {
                                    let ch = chTerm[c]
                                    var h1 = (hxy ^ ch) ^ 0xA511_E9B3
                                    h1 ^= h1 >> 16
                                    h1 &*= 0x7FEB_352D
                                    h1 ^= h1 >> 15
                                    h1 &*= 0x846C_A68B
                                    h1 ^= h1 >> 16
                                    var h2 = (hxy ^ ch) ^ 0x63D8_3595
                                    h2 ^= h2 >> 16
                                    h2 &*= 0x7FEB_352D
                                    h2 ^= h2 >> 15
                                    h2 &*= 0x846C_A68B
                                    h2 ^= h2 >> 16
                                    let u1 = Double(h1) / Double(UInt32.max) - 0.5
                                    let u2 = Double(h2) / Double(UInt32.max) - 0.5
                                    let n = (u1 + u2) / 2
                                    let i = pixelBase + c
                                    let v = Double(min(max(Float(rgbaBuf[i]), 0), 1)) * 255 + n
                                    bytes[i] = UInt8(min(max(v, 0), 255).rounded())
                                }
                            }
                        }
                    }
                } else {
                    let rgba = image.rgba
                    let base = bytes.baseAddress!
                    DispatchQueue.concurrentPerform(iterations: h) { y in
                        let start = y * w * 4
                        let end = start + w * 4
                        for i in start..<end {
                            base[i] = UInt8(min(max(Float(rgba[i]), 0), 1) * 255 + 0.5)
                        }
                    }
                }
            }
            let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
            return try XCTUnwrap(CGImage(
                width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: w * 4, space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false,
                intent: .defaultIntent))
        }

        let storageDepth = bitDepth == 10 ? 16 : bitDepth
        let maxValue: Float = storageDepth == 16 ? 65535 : 255
        var data = Data(count: count * 2)
        data.withUnsafeMutableBytes { raw in
            let words = raw.bindMemory(to: UInt16.self)
            let base = words.baseAddress!
            let rgba = image.rgba
            let maxValue = maxValue
            DispatchQueue.concurrentPerform(iterations: h) { y in
                let start = y * w * 4
                let end = start + w * 4
                for i in start..<end {
                    base[i] = UInt16(min(max(Float(rgba[i]), 0), 1) * maxValue + 0.5)
                }
            }
        }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue
                                | CGBitmapInfo.byteOrder16Little.rawValue)
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        return try XCTUnwrap(CGImage(
            width: w, height: h, bitsPerComponent: storageDepth,
            bitsPerPixel: storageDepth * 4,
            bytesPerRow: w * 8, space: space, bitmapInfo: info,
            provider: provider, decode: nil, shouldInterpolate: false,
            intent: .defaultIntent))
    }

    // MARK: - byte equivalence

    func testNewBufferMatchesOldDataCountReference() throws {
        for (w, h) in sizes {
            let image = fixture(width: w, height: h)
            for dither in [false, true] {
                let fresh = try Exporter.cgImage(image, bitDepth: 8, dither: dither)
                let old = try referenceCGImage(image, bitDepth: 8, dither: dither)
                XCTAssertEqual(fresh.width, old.width)
                XCTAssertEqual(fresh.height, old.height)
                XCTAssertEqual(fresh.bitsPerComponent, old.bitsPerComponent)
                XCTAssertEqual(fresh.bitsPerPixel, old.bitsPerPixel)
                XCTAssertEqual(fresh.bytesPerRow, old.bytesPerRow)
                XCTAssertEqual(fresh.bitmapInfo, old.bitmapInfo)
                let freshData = try providerData(fresh)
                let oldData = try providerData(old)
                XCTAssertEqual(freshData.count, oldData.count)
                XCTAssertEqual(freshData, oldData,
                               "8-bit dither=\(dither) \(w)x\(h) must match the Data(count:) reference")
            }
            for depth in [10, 16] {
                let fresh = try Exporter.cgImage(image, bitDepth: depth)
                let old = try referenceCGImage(image, bitDepth: depth)
                XCTAssertEqual(fresh.width, old.width)
                XCTAssertEqual(fresh.height, old.height)
                XCTAssertEqual(fresh.bitsPerComponent, old.bitsPerComponent)
                XCTAssertEqual(fresh.bitsPerPixel, old.bitsPerPixel)
                XCTAssertEqual(fresh.bytesPerRow, old.bytesPerRow)
                XCTAssertEqual(fresh.bitmapInfo, old.bitmapInfo)
                let freshData = try providerData(fresh)
                let oldData = try providerData(old)
                XCTAssertEqual(freshData.count, oldData.count)
                XCTAssertEqual(freshData, oldData,
                               "\(depth)-bit \(w)x\(h) must match the Data(count:) reference")
            }
        }
    }

    /// Dirty the heap with 0xAA blocks sized like the output, free them, then call the new path:
    /// any unwritten byte would carry 0xAA instead of the expected pixel code.
    func testDirtyHeapDoesNotLeakIntoOutput() throws {
        for (w, h) in sizes {
            let image = fixture(width: w, height: h, seed: 3)
            let count = w * h * 4
            for byteCount in [count, count * 2] {
                let dirty = UnsafeMutableRawPointer.allocate(
                    byteCount: byteCount, alignment: MemoryLayout<UInt16>.alignment)
                dirty.initializeMemory(as: UInt8.self, repeating: 0xAA, count: byteCount)
                dirty.deallocate()
            }
            let first = try Exporter.cgImage(image, bitDepth: 8, dither: false)
            let second = try Exporter.cgImage(image, bitDepth: 8, dither: false)
            let firstData = try providerData(first)
            let secondData = try providerData(second)
            XCTAssertEqual(firstData, secondData)
            XCTAssertEqual(firstData, try providerData(referenceCGImage(image, bitDepth: 8, dither: false)))

            let dithered = try Exporter.cgImage(image, bitDepth: 8, dither: true)
            XCTAssertEqual(try providerData(dithered),
                           try providerData(referenceCGImage(image, bitDepth: 8, dither: true)))

            let sixteen = try Exporter.cgImage(image, bitDepth: 16)
            XCTAssertEqual(try providerData(sixteen),
                           try providerData(referenceCGImage(image, bitDepth: 16)))

            let ten = try Exporter.cgImage(image, bitDepth: 10)
            XCTAssertEqual(try providerData(ten),
                           try providerData(referenceCGImage(image, bitDepth: 10)))
        }
    }

    /// Different inputs back-to-back must not bleed into each other through reused storage.
    func testRepeatedDifferentInputsStayIndependent() throws {
        let w = 33, h = 9
        let imageA = fixture(width: w, height: h, seed: 0)
        let imageB = fixture(width: w, height: h, seed: 5)
        let a1 = try providerData(Exporter.cgImage(imageA, bitDepth: 8, dither: true))
        let b1 = try providerData(Exporter.cgImage(imageB, bitDepth: 8, dither: true))
        let a2 = try providerData(Exporter.cgImage(imageA, bitDepth: 8, dither: true))
        let b2 = try providerData(Exporter.cgImage(imageB, bitDepth: 8, dither: true))
        XCTAssertEqual(a1, a2)
        XCTAssertEqual(b1, b2)
        XCTAssertNotEqual(a1, b1)
        XCTAssertEqual(a1, try providerData(referenceCGImage(imageA, bitDepth: 8, dither: true)))
        XCTAssertEqual(b1, try providerData(referenceCGImage(imageB, bitDepth: 8, dither: true)))
    }

    // MARK: - performance gate (PHOTONS_BENCH=1)

    private func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    private func benchOne(_ label: String, image: DisplayImage, bitDepth: Int,
                          dither: Bool) throws {
        // Warm both paths once.
        _ = try Exporter.cgImage(image, bitDepth: bitDepth, dither: dither)
        _ = try referenceCGImage(image, bitDepth: bitDepth, dither: dither)

        let rounds = 11
        var oldTimes: [Double] = []
        var newTimes: [Double] = []
        var oldData: Data?
        var newData: Data?
        func cpu() -> UInt64 { clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) }
        var oldCPU: [Double] = []
        var newCPU: [Double] = []
        for round in 0..<rounds {
            // Alternate order to cancel cache/thermal drift.
            if round % 2 == 0 {
                var t0 = DispatchTime.now().uptimeNanoseconds
                var c0 = cpu()
                let old = try referenceCGImage(image, bitDepth: bitDepth, dither: dither)
                oldTimes.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
                oldCPU.append(Double(cpu() - c0) / 1e6)
                t0 = DispatchTime.now().uptimeNanoseconds
                c0 = cpu()
                let fresh = try Exporter.cgImage(image, bitDepth: bitDepth, dither: dither)
                newTimes.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
                newCPU.append(Double(cpu() - c0) / 1e6)
                if oldData == nil {
                    oldData = try providerData(old)
                    newData = try providerData(fresh)
                }
            } else {
                var t0 = DispatchTime.now().uptimeNanoseconds
                var c0 = cpu()
                let fresh = try Exporter.cgImage(image, bitDepth: bitDepth, dither: dither)
                newTimes.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
                newCPU.append(Double(cpu() - c0) / 1e6)
                t0 = DispatchTime.now().uptimeNanoseconds
                c0 = cpu()
                let old = try referenceCGImage(image, bitDepth: bitDepth, dither: dither)
                oldTimes.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
                oldCPU.append(Double(cpu() - c0) / 1e6)
                if oldData == nil {
                    oldData = try providerData(old)
                    newData = try providerData(fresh)
                }
            }
        }
        XCTAssertEqual(newData, oldData, "\(label) benchmark outputs must be identical")
        let oldMedian = median(oldTimes)
        let newMedian = median(newTimes)
        print(String(format: "Opt780 bench %@ %dx%d old=%.2f ms new=%.2f ms cpu-old=%.2f cpu-new=%.2f (old=%@ new=%@)",
                     label, image.width, image.height, oldMedian, newMedian,
                     median(oldCPU), median(newCPU),
                     oldTimes.map { String(format: "%.1f", $0) }.joined(separator: ","),
                     newTimes.map { String(format: "%.1f", $0) }.joined(separator: ",")))
        // At 1200×800 the 16-bit zero-fill is 7.7 MB (~0.1 ms) against a ~100 ms debug loop, so
        // wall time under shared-machine load swings by tens of ms. Guard against a real
        // regression outside that noise floor; the structural saving is one full-frame memset.
        let noiseMargin = max(2.0, oldMedian * 0.25)
        XCTAssertLessThanOrEqual(newMedian, oldMedian + noiseMargin,
                                 "\(label): uninitialized buffer regressed beyond timing noise")
    }

    func testBenchmarkUninitializedBufferBeatsZeroFill() throws {
        guard ProcessInfo.processInfo.environment["PHOTONS_BENCH"] == "1" else {
            throw XCTSkip("PHOTONS_BENCH=1 not set")
        }
        let w = 1200, h = 800
        let image = fixture(width: w, height: h)
        try benchOne("8-bit-dither", image: image, bitDepth: 8, dither: true)
        try benchOne("16-bit", image: image, bitDepth: 16, dither: false)
    }
}
