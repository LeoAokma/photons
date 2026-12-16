import XCTest
import Metal
@testable import PhotonsCore

/// 626 — `rgba16Float` readback is a bit copy into `[Float16]`, not a zeroed `[UInt8]` plus a
/// per-element `Float16(bitPattern:)` conversion. Both the direct `.shared` path and the `.private`
/// blit path must preserve every half-float bit pattern exactly, including -0, subnormals and max.
final class RenderReadback626Tests: XCTestCase {

    private let width = 16
    private let height = 8

    /// Interesting half-float bit patterns, cycled across every channel so no two channels within a
    /// pixel share the same value and any row/stride mistake shifts visible bits.
    private let patterns: [UInt16] = [
        0x0000, // +0
        0x8000, // -0
        0x3C00, // 1
        0xBC00, // -1
        0x3800, // 0.5
        0x7BFF, // max finite
        0x0001, // smallest positive subnormal
        0x8001, // smallest negative subnormal
        0xC400, // -4
        0x35D5, // ~0.364
        0x4900, // 10
        0xB800, // -0.5
        0x7C00, // +inf
        0xFC00, // -inf
        0x3E00, // 1.5
        0xAE66, // small negative
    ]

    private func inputPixels() -> [Float16] {
        let count = width * height * 4
        return (0..<count).map { i in
            Float16(bitPattern: patterns[i % patterns.count])
        }
    }

    private func makeSharedTexture(_ device: MTLDevice, _ input: [Float16]) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        let texture = try XCTUnwrap(device.makeTexture(descriptor: desc))
        input.withUnsafeBytes { raw in
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: raw.baseAddress!, bytesPerRow: width * 8)
        }
        return texture
    }

    private func makePrivateTexture(_ device: MTLDevice, _ input: [Float16]) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        desc.usage = [.shaderRead]
        desc.storageMode = .private
        let texture = try XCTUnwrap(device.makeTexture(descriptor: desc))
        let rowBytes = width * 8
        let alignedRow = (rowBytes + 255) & ~255
        let staging = try XCTUnwrap(device.makeBuffer(length: alignedRow * height,
                                                      options: .storageModeShared))
        let source = staging.contents().assumingMemoryBound(to: UInt8.self)
        input.withUnsafeBytes { raw in
            let src = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
            for row in 0..<height {
                memcpy(source + row * alignedRow, src + row * rowBytes, rowBytes)
            }
        }
        guard let queue = device.makeCommandQueue(),
              let cb = queue.makeCommandBuffer(),
              let blit = cb.makeBlitCommandEncoder() else {
            throw XCTSkip("no command queue")
        }
        blit.copy(from: staging, sourceOffset: 0,
                  sourceBytesPerRow: alignedRow, sourceBytesPerImage: alignedRow * height,
                  sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: texture, destinationSlice: 0, destinationLevel: 0,
                  destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        if let err = cb.error { throw err }
        return texture
    }

    private func assertBitExact(_ texture: MTLTexture, input: [Float16]) throws {
        let out = try RenderGraph.readHalfFloats(texture)
        XCTAssertEqual(out.count, input.count)
        // Reference: the old raw-bytes loop, bit for bit.
        let reference: [Float16] = input.withUnsafeBytes { raw in
            (0..<input.count).map { i in
                Float16(bitPattern: raw.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self))
            }
        }
        var checked = 0
        for i in 0..<input.count {
            XCTAssertEqual(out[i].bitPattern, input[i].bitPattern, "index \(i)")
            XCTAssertEqual(out[i].bitPattern, reference[i].bitPattern, "reference index \(i)")
            checked += 1
        }
        print("RenderReadback626: checked \(checked)/\(input.count) bit patterns")
    }

    func testDirectHalfFloatReadbackMatchesBitPatterns() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let input = inputPixels()
        let texture = try makeSharedTexture(device, input)
        try assertBitExact(texture, input: input)
    }

    func testPrivateBlitPathMatchesTheSameBitPatterns() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let input = inputPixels()
        let texture = try makePrivateTexture(device, input)
        try assertBitExact(texture, input: input)
    }
}
