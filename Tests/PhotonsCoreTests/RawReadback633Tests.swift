import XCTest
import Metal
@testable import PhotonsCore

/// 633 — `rgba16Float` readback goes straight into uninitialised `[Float16]` storage. The bytes
/// are compared by `bitPattern`, so every pattern (including −0 and subnormals) must survive
/// exactly; clamping or truncating the row stride turns this red.
final class RawReadback633Tests: XCTestCase {
    func testReadHalfFloatsPreservesEveryBitPattern() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("no Metal device")
        }
        let w = 16, h = 8
        let patterns: [UInt16] = [
            0x0000, 0x8000, 0x3C00, 0xBC00, 0x3800,
            0x7BFF, 0x0001, 0xC000, 0xFBFF, 0x8001,
            0x7C00, 0xFC00, 0x7E00, 0x0002, 0x3555, 0xBFFF,
        ]
        var input = [UInt16](repeating: 0, count: w * h * 4)
        for i in 0..<input.count {
            input[i] = patterns[i % patterns.count]
        }

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = [.shaderRead]
        let texture = try XCTUnwrap(device.makeTexture(descriptor: desc))
        input.withUnsafeBytes { raw in
            texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0,
                            withBytes: raw.baseAddress!,
                            bytesPerRow: w * 4 * MemoryLayout<UInt16>.size)
        }

        let output = try HalfFloatReadback.read(texture)
        XCTAssertEqual(output.count, w * h * 4)
        var mismatches = 0
        for i in 0..<input.count where output[i].bitPattern != input[i] {
            mismatches += 1
            if mismatches <= 4 {
                XCTFail("index \(i): expected 0x\(String(input[i], radix: 16)), got 0x\(String(output[i].bitPattern, radix: 16))")
            }
        }
        XCTAssertEqual(mismatches, 0)
        print("readback633: compared \(output.count) elements, \(mismatches) mismatches")
    }
}
