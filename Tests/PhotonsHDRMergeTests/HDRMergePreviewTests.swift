import XCTest
import CoreGraphics
@testable import PhotonsHDRMerge
import PhotonsPanorama

final class HDRMergePreviewTests: XCTestCase {
    private let W = 160
    private let H = 120
    private let discCenter = (60.0, 70.0)
    private let discRadius = 18.0

    private func bgRGB(_ x: Double, _ y: Double) -> (Float, Float, Float) {
        let base = 0.085 + 0.018 * sin(0.09 * x + 0.11 * y) + 0.010 * sin(0.31 * x - 0.27 * y + 1.0)
        return (Float(base * 1.04), Float(base), Float(base * 0.94))
    }

    private func inStaticPatch(_ x: Double, _ y: Double) -> Bool {
        x >= 126.0 && y < 22.0
    }

    /// Three frames around `bg` (k={1, 0.25, 4}); the bright frame carries a bright disc only there.
    private func makeFrames(discInBright: Bool) -> [HDRMergeFrame] {
        let ks: [Float] = [1.0, 0.25, 4.0]
        var out: [HDRMergeFrame] = []
        for k in ks {
            var rgb = [Float](repeating: 0, count: W * H * 3)
            for y in 0..<H {
                for x in 0..<W {
                    let px = Double(x) + 0.5, py = Double(y) + 0.5
                    var c = bgRGB(px, py)
                    if inStaticPatch(px, py) {
                        c = (0.30, 0.30, 0.30)
                    }
                    if discInBright && k == 4.0 {
                        let dx = px - discCenter.0, dy = py - discCenter.1
                        if dx * dx + dy * dy <= discRadius * discRadius {
                            c = (0.19, 0.19, 0.19)
                        }
                    }
                    let o = (y * W + x) * 3
                    rgb[o] = min(c.0 * k, 1.0)
                    rgb[o + 1] = min(c.1 * k, 1.0)
                    rgb[o + 2] = min(c.2 * k, 1.0)
                }
            }
            out.append(HDRMergeFrame(width: W, height: H, rgb: rgb))
        }
        return out
    }

    private func pixels(of image: CGImage) -> [UInt8] {
        let width = image.width
        let height = image.height
        var out = [UInt8](repeating: 0, count: width * height * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: &out, width: width, height: height,
                                bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return out
    }

    private func redMaskPixelCount(_ image: CGImage) -> Int {
        let bytes = pixels(of: image)
        var count = 0
        for p in 0..<(image.width * image.height) {
            let r = bytes[p * 4]
            let g = bytes[p * 4 + 1]
            let b = bytes[p * 4 + 2]
            if r >= 180 && g <= 110 && b <= 110 { count += 1 }
        }
        return count
    }

    private static func fixture(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // PhotonsHDRMergeTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // package root
            .appendingPathComponent("Tests/Fixtures/\(name)")
    }

    private static var bracketURLs: [URL] {
        [fixture("hdr-bracket-a.dng"), fixture("hdr-bracket-b.dng")]
    }

    // MARK: - 1 · red ghost overlay vs none

    func testHighDeghostPaintsRedGhostMaskAndNoneDoesNot() throws {
        let frames = makeFrames(discInBright: true)
        let high = try HDRMergePreviewRenderer.render(frames: frames, deghost: .high)
        XCTAssertEqual(high.image.width, W)
        XCTAssertEqual(high.image.height, H)
        XCTAssertEqual(high.width, W)
        XCTAssertEqual(high.height, H)
        XCTAssertEqual(high.deghost, .high)
        XCTAssertGreaterThan(high.ghostFraction, 0.001,
                             "moving disc must register as ghosting (ghostFraction=\(high.ghostFraction))")
        let highRed = redMaskPixelCount(high.image)
        XCTAssertGreaterThan(highRed, 0, "high deghost must paint red overlay pixels")

        let none = try HDRMergePreviewRenderer.render(frames: frames, deghost: .none)
        XCTAssertEqual(none.deghost, .none)
        XCTAssertEqual(none.ghostFraction, 0)
        XCTAssertEqual(redMaskPixelCount(none.image), 0, "deghost .none must not paint red")
        XCTAssertEqual(none.image.width, W)
        XCTAssertEqual(none.image.height, H)
        print("1 high ghostFraction=\(high.ghostFraction) redPixels=\(highRed) noneRed=0")
    }

    // MARK: - 2 · low / high results carry the requested level

    func testLowAndHighRenderReadableImagesWithFractionInRange() throws {
        let frames = makeFrames(discInBright: true)
        for level in [HDRMergeDeghost.low, .high] {
            let result = try HDRMergePreviewRenderer.render(frames: frames, deghost: level)
            XCTAssertEqual(result.deghost, level)
            XCTAssertEqual(result.image.width, W)
            XCTAssertEqual(result.image.height, H)
            XCTAssertGreaterThan(result.ghostFraction, 0,
                                 "\(level) ghostFraction must be > 0")
            XCTAssertLessThanOrEqual(result.ghostFraction, 1)
            print("2 \(level.rawValue) ghostFraction=\(result.ghostFraction) red=\(redMaskPixelCount(result.image))")
        }
    }

    // MARK: - 3 · real bracket session decodes once and re-merges per level

    func testSessionDecodesOnceAndReMergesPerDeghostLevel() throws {
        let urls = Self.bracketURLs
        let initStart = Date()
        let session = try HDRMergePreviewSession(urls: urls, previewLongEdge: 512)
        let initSeconds = Date().timeIntervalSince(initStart)
        XCTAssertEqual(session.previewLongEdge, 512)
        XCTAssertEqual(session.decodeCount, 2)
        let longEdge = max(session.previewWidth, session.previewHeight)
        XCTAssertGreaterThan(longEdge, 0)
        XCTAssertLessThanOrEqual(longEdge, 512)
        XCTAssertEqual(session.previewWidth, 512)
        print("3 previewSize=\(session.previewWidth)x\(session.previewHeight) init=\(String(format: "%.3f", initSeconds))s")

        let noneStart = Date()
        let none = try session.render(deghost: .none)
        let noneSeconds = Date().timeIntervalSince(noneStart)
        XCTAssertEqual(session.mergeCount, 1)
        XCTAssertEqual(session.decodeCount, 2)
        XCTAssertEqual(none.ghostFraction, 0)
        XCTAssertEqual(none.width, session.previewWidth)
        XCTAssertEqual(none.height, session.previewHeight)
        XCTAssertEqual(none.image.width, session.previewWidth)
        XCTAssertEqual(none.image.height, session.previewHeight)

        let highStart = Date()
        let high = try session.render(deghost: .high)
        let highSeconds = Date().timeIntervalSince(highStart)
        XCTAssertEqual(session.mergeCount, 2)
        XCTAssertEqual(session.decodeCount, 2, "switching level must not decode again")
        XCTAssertEqual(high.deghost, .high)
        XCTAssertEqual(high.image.width, none.image.width)
        XCTAssertEqual(high.image.height, none.image.height)
        XCTAssertGreaterThanOrEqual(high.ghostFraction, 0)
        print("3a real timings: init=\(String(format: "%.3f", initSeconds))s "
              + "render(.none)=\(String(format: "%.3f", noneSeconds))s "
              + "render(.high)=\(String(format: "%.3f", highSeconds))s "
              + "highGhostFraction=\(high.ghostFraction)")
    }

    // MARK: - 4 · cancellation

    func testCancelledTokenThrowsCancellationError() throws {
        let urls = Self.bracketURLs
        let cancelledBefore = PanoramaCancellation()
        cancelledBefore.cancel()
        XCTAssertThrowsError(try HDRMergePreviewSession(urls: urls,
                                                         previewLongEdge: 256,
                                                         cancellation: cancelledBefore)) { error in
            XCTAssertTrue(error is CancellationError, "expected CancellationError, got \(error)")
        }

        let session = try HDRMergePreviewSession(urls: urls, previewLongEdge: 256)
        let cancelledAfter = PanoramaCancellation()
        cancelledAfter.cancel()
        XCTAssertThrowsError(try session.render(deghost: .high, cancellation: cancelledAfter)) { error in
            XCTAssertTrue(error is CancellationError, "expected CancellationError, got \(error)")
        }
        XCTAssertEqual(session.mergeCount, 0)
        XCTAssertEqual(session.decodeCount, 2)
    }
}
