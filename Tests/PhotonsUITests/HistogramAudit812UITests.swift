import XCTest
import Metal
import PhotonsCore
@testable import PhotonsUI

/// 812 — F83: a pointer over an excluded texel of the scene-linear sample grid must not print
/// `−65504.0000 越界`; it has no reading. Real negative light keeps its signed `.linear` channel.
@MainActor
final class HistogramAudit812UITests: XCTestCase {

    private func makeFrame(grid: LinearSample, photoRect: ImageRect) throws
        -> LoupeController.FrameResult {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("no Metal device")
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false)
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        let canvas = ImageSize(width: max(photoRect.width, 1), height: max(photoRect.height, 1))
        let rect = ImageRect(x: 0, y: 0, width: canvas.width, height: canvas.height)
        return LoupeController.FrameResult(
            texture: texture, canvas: canvas, content: canvas, photoRect: rect,
            presentRect: rect, outputWindow: nil, decodeScale: 1, decodeMilliseconds: 0,
            renderMilliseconds: 0, usedCachedDecode: true, capabilities: nil, primaries: .sRGB,
            editRevision: 0, edit: .neutral, displayHash: nil, zoom: 1, headroom: 1,
            window: canvas, clipped: nil, sceneLinearSample: grid, mode: .edited,
            trace: RenderTrace(), whiteBalanceGain: SIMD3<Double>(1, 1, 1),
            frameInCanvas: canvas, frameOrigin: SIMD2<Float>(0, 0), expandedCanvas: nil,
            neverUpscalesContent: false)
    }

    func testF83PointerOverSentinelHasNoReadingAndRealNegativeStaysLinear() throws {
        let w = 2, h = 1
        let sentinel = Float16(-65504)
        var rgba = [Float16](repeating: 0, count: w * h * 4)
        rgba[0] = sentinel; rgba[1] = sentinel; rgba[2] = sentinel; rgba[3] = sentinel
        rgba[4] = Float16(-0.02); rgba[5] = Float16(0.2); rgba[6] = Float16(0.3); rgba[7] = 1
        let grid = LinearSample(width: w, height: h, rgba: rgba)
        let frame = try makeFrame(grid: grid,
                                  photoRect: ImageRect(x: 0, y: 0, width: w, height: h))

        let excluded = LoupeController.sample(frame, x: 0, y: 0, histogram: nil)
        XCTAssertNil(excluded, "an excluded texel has no pointer reading, not −65504")
        if let excluded {
            XCTAssertFalse(excluded.channelTexts.contains { $0.contains("越界") },
                           "the sentinel must not print 越界: \(excluded.channelTexts)")
        }

        let negative = try XCTUnwrap(LoupeController.sample(frame, x: 1, y: 0, histogram: nil),
                                     "real negative light must stay a reading")
        XCTAssertEqual(negative.source, .sceneLinear)
        if case .linear(let red) = negative.channels[0] {
            XCTAssertEqual(red, Double(Float(Float16(-0.02))), accuracy: 1e-6)
        } else {
            XCTFail("real negative red must stay .linear, got \(negative.channels)")
        }
        XCTAssertEqual(negative.channels[1], PointerPixel.Level.channel(linear: 0.2))
        XCTAssertEqual(negative.channels[2], PointerPixel.Level.channel(linear: 0.3))
        XCTAssertTrue(negative.channelTexts[0].contains("−0.0200"))
        XCTAssertTrue(negative.channelTexts[0].contains("越界"))
    }
}
