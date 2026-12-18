import XCTest
import Foundation
import CoreGraphics
import Metal
@testable import PhotonsUI

/// 775 — HD thumbnail read-back: single `Data` carrying the texture read-back end to end, with the
/// peak scan and row flip run per row in parallel. The old path is reproduced verbatim in this file
/// as the reference: both must emit byte-identical bitmaps, the same row order (top row = top) and
/// the same content headroom.
final class Opt775ThumbnailReadbackTests: XCTestCase {

    private let decoder = ThumbnailHDRDecoder.shared

    // MARK: - fixtures

    private func space() throws -> CGColorSpace {
        try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3))
    }

    private func device() throws -> MTLDevice {
        try XCTUnwrap(MTLCreateSystemDefaultDevice(), "Metal device required for read-back tests")
    }

    private func makeTexture(device: MTLDevice, width: Int, height: Int) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        descriptor.storageMode = .shared
        let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        let words = patternWords(width: width, height: height)
        words.withUnsafeBytes { buffer in
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: buffer.baseAddress!, bytesPerRow: width * 8)
        }
        return texture
    }

    /// Deterministic half-float RGBA with a wide range, per-pixel variation and hard highlights well
    /// above SDR white on both small and large shapes. Alpha is deliberately erratic so a peak scan
    /// that wrongly includes it (or drops a channel) changes headroom.
    private func patternWords(width: Int, height: Int) -> [UInt16] {
        var words = [UInt16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let seed = (x &* 37) &+ (y &* 17)
                let base = Float((seed % 251)) / 100.0
                let r: Float = (x == width - 1 && y == height - 1) ? 3.5 : min(base, 1.7)
                let g: Float = ((seed &+ 53) % 197) == 0 ? 5.25 : base * 0.5
                let b: Float = ((seed &+ 91) % 173) == 0 ? 0.125 : base * 0.75
                let a: Float = (seed % 5 == 0) ? 0.0 : 2.0
                words[i] = Float16(r).bitPattern
                words[i + 1] = Float16(g).bitPattern
                words[i + 2] = Float16(b).bitPattern
                words[i + 3] = Float16(a).bitPattern
            }
        }
        return words
    }

    // MARK: - reference (pre-775 implementation, verbatim semantics)

    private func referenceMakeCGImage(from texture: MTLTexture,
                                      space: CGColorSpace) -> CGImage? {
        let width = texture.width, height = texture.height
        guard width > 0, height > 0 else { return nil }
        let bytesPerRow = width * 8
        var halves = [UInt16](repeating: 0, count: width * height * 4)
        halves.withUnsafeMutableBytes { buffer in
            texture.getBytes(buffer.baseAddress!, bytesPerRow: bytesPerRow,
                             from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }

        var peak: Float = 0
        halves.withUnsafeBufferPointer { src in
            var i = 0
            while i < src.count {
                peak = max(peak, max(Float(Float16(bitPattern: src[i])),
                                     max(Float(Float16(bitPattern: src[i + 1])),
                                         Float(Float16(bitPattern: src[i + 2])))))
                i += 4
            }
        }
        let headroom = max(1, min(peak, 16))

        let rowBytes = width * 8
        if height > 1 {
            halves.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return }
                let scratch = UnsafeMutableRawPointer.allocate(byteCount: rowBytes, alignment: 8)
                defer { scratch.deallocate() }
                for y in 0..<(height / 2) {
                    let a = base + y * rowBytes
                    let b = base + (height - 1 - y) * rowBytes
                    memcpy(scratch, a, rowBytes)
                    memcpy(a, b, rowBytes)
                    memcpy(b, scratch, rowBytes)
                }
            }
        }

        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue
                                      | CGBitmapInfo.floatComponents.rawValue
                                      | CGBitmapInfo.byteOrder16Little.rawValue)
        let data = halves.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        if #available(macOS 15.0, *) {
            return CGImage(headroom: headroom, width: width, height: height,
                           bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: bytesPerRow,
                           space: space, bitmapInfo: bitmapInfo, provider: provider,
                           decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
        return CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64,
                       bytesPerRow: bytesPerRow, space: space, bitmapInfo: bitmapInfo,
                       provider: provider, decode: nil, shouldInterpolate: true,
                       intent: .defaultIntent)
    }

    // MARK: - bit-equivalence

    func testSingleBufferReadbackIsBitIdenticalToReferenceAcrossShapesAndHeadroom() throws {
        let device = try device()
        let colorSpace = try space()
        // Odd widths/heights, height 1, widths not multiples of 4, tiny serial shapes and a
        // parallel-path shape (height >= 16 and >= 64 KiB).
        let shapes: [(width: Int, height: Int)] = [
            (1, 1), (7, 1), (13, 17), (31, 5), (5, 33), (40, 20), (33, 17),
            (257, 129),
        ]
        for shape in shapes {
            let texture = try makeTexture(device: device, width: shape.width, height: shape.height)
            let new = try XCTUnwrap(decoder.makeCGImage(from: texture, space: colorSpace),
                                    "new \(shape.width)x\(shape.height)")
            let old = try XCTUnwrap(referenceMakeCGImage(from: texture, space: colorSpace),
                                    "old \(shape.width)x\(shape.height)")

            XCTAssertEqual(new.width, old.width)
            XCTAssertEqual(new.height, old.height)
            XCTAssertEqual(new.bitsPerComponent, old.bitsPerComponent)
            XCTAssertEqual(new.bitsPerPixel, old.bitsPerPixel)
            XCTAssertEqual(new.bytesPerRow, old.bytesPerRow)

            let newBytes = try XCTUnwrap(new.dataProvider?.data as Data?,
                                         "new provider data \(shape.width)x\(shape.height)")
            let oldBytes = try XCTUnwrap(old.dataProvider?.data as Data?,
                                         "old provider data \(shape.width)x\(shape.height)")
            XCTAssertEqual(newBytes.count, oldBytes.count,
                           "byte count \(shape.width)x\(shape.height)")
            if newBytes != oldBytes {
                let a = [UInt8](newBytes), b = [UInt8](oldBytes)
                let first = zip(a, b).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? -1
                XCTFail("pixel bytes differ for \(shape.width)x\(shape.height), first mismatch at \(first)")
            }

            if #available(macOS 15.0, *) {
                XCTAssertEqual(new.contentHeadroom, old.contentHeadroom, accuracy: 0,
                               "headroom \(shape.width)x\(shape.height)")
            }
        }
    }

    func testHighlightHeadroomIsPreservedAndAlphaExcluded() throws {
        let device = try device()
        let colorSpace = try space()
        let width = 19, height = 23
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        descriptor.storageMode = .shared
        let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        var words = [UInt16](repeating: 0, count: width * height * 4)
        for p in 0..<(width * height) {
            let i = p * 4
            words[i] = Float16(0.25).bitPattern
            words[i + 1] = Float16(0.5).bitPattern
            words[i + 2] = Float16(p == 37 ? 2.25 : 0.75).bitPattern
            words[i + 3] = Float16(9.0).bitPattern // alpha must not drive headroom
        }
        words.withUnsafeBytes { buffer in
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: buffer.baseAddress!, bytesPerRow: width * 8)
        }
        let image = try XCTUnwrap(decoder.makeCGImage(from: texture, space: colorSpace))
        let reference = try XCTUnwrap(referenceMakeCGImage(from: texture, space: colorSpace))
        if #available(macOS 15.0, *) {
            XCTAssertEqual(image.contentHeadroom, reference.contentHeadroom, accuracy: 0)
            XCTAssertEqual(Double(image.contentHeadroom), 2.25, accuracy: 0.001,
                           "headroom must come from RGB peak, not alpha")
        }
        XCTAssertEqual(try XCTUnwrap(image.dataProvider?.data as Data?),
                       try XCTUnwrap(reference.dataProvider?.data as Data?))
    }

    // MARK: - benchmark (PHOTONS_BENCH=1)

    func testBenchParallelSingleBufferReadbackBeatsSerialReference() throws {
        guard ProcessInfo.processInfo.environment["PHOTONS_BENCH"] == "1" else {
            throw XCTSkip("set PHOTONS_BENCH=1 to measure Opt775 read-back")
        }
        let device = try device()
        let colorSpace = try space()
        let width = 1920, height = 1280
        let texture = try makeTexture(device: device, width: width, height: height)

        // Warm both implementations and the texture's page residency.
        _ = autoreleasepool { decoder.makeCGImage(from: texture, space: colorSpace) }
        _ = autoreleasepool { referenceMakeCGImage(from: texture, space: colorSpace) }

        var oldTimes: [Double] = []
        var newTimes: [Double] = []
        let rounds = 7
        for round in 0..<rounds {
            let oldFirst = round % 2 == 0
            if oldFirst {
                oldTimes.append(try measure { _ = self.referenceMakeCGImage(from: texture, space: colorSpace) })
                newTimes.append(try measure { _ = self.decoder.makeCGImage(from: texture, space: colorSpace) })
            } else {
                newTimes.append(try measure { _ = self.decoder.makeCGImage(from: texture, space: colorSpace) })
                oldTimes.append(try measure { _ = self.referenceMakeCGImage(from: texture, space: colorSpace) })
            }
        }
        let oldMedian = oldTimes.sorted()[rounds / 2]
        let newMedian = newTimes.sorted()[rounds / 2]
        print(String(format: "Opt775 bench 1920x1280: old %.3f ms · new %.3f ms · median of %d rounds",
                     oldMedian, newMedian, rounds))
        XCTAssertLessThan(newMedian, oldMedian,
                          "single-buffer parallel read-back must beat the serial double-copy path")
    }

    private func measure(_ body: () throws -> Void) throws -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        try autoreleasepool { try body() }
        let end = DispatchTime.now().uptimeNanoseconds
        return Double(end - start) / 1_000_000.0
    }
}
