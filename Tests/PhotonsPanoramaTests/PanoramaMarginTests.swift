import XCTest
@testable import PhotonsPanorama

final class PanoramaMarginTests: XCTestCase {
    func testOnlyASmallStaticPatchInMovingOverlapAndRejectAmbiguousOrders() throws {
        let width = 768, height = 512, dx = 624, dy = 4
        var seed: UInt64 = 187
        func noise() -> [Double] {
            (0..<(width * height)).map { _ in
                seed = seed &* 6364136223846793005 &+ 1
                return Double(seed >> 32) / Double(UInt32.max)
            }
        }
        let left = GrayRaster(width: width, height: height, values: noise())
        var right = noise()
        func match() throws -> CGPoint? {
            let b = GrayRaster(width: width, height: height, values: right)
            return try TranslationRegistration.horizontalMarginMatch(left, b, cancellation: .init())?.offset
        }
        XCTAssertNil(try match())
        for y in 200..<312 {
            for x in 0..<(width - dx) {
                right[y * width + x] = left.values[(y + dy) * width + x + dx]
            }
        }
        let offset = try XCTUnwrap(match())
        XCTAssertEqual(offset.x, Double(dx), accuracy: 0.2)
        XCTAssertEqual(offset.y, Double(dy), accuracy: 0.2)
        for y in 200..<312 {
            for x in 0..<(width - dx) {
                right[y * width + x + dx] = left.values[(y + dy) * width + x]
            }
        }
        XCTAssertNil(try match())
    }

    func testCoastalPairsInBothOrdersWithAndWithoutBindings() throws {
        guard let directory = ProcessInfo.processInfo.environment["PHOTONS_COAST_DIR"] else {
            throw XCTSkip("Set PHOTONS_COAST_DIR to the CFV 100C field captures.")
        }
        var row = PanoramaAxisBindings()
        row.bind([0, 1], on: .row)
        // Independent measurements on the camera previews in native pixels.
        for (id, dx, dy) in [(1470, 9622.0, 77.0), (1455, -9648.0, -29.0)] {
            let pair = [id, id - 1].map {
                URL(fileURLWithPath: directory).appendingPathComponent(String(format: "B%07d.3FR", $0))
            }
            for direction in [1.0, -1.0] {
                let urls = direction == 1 ? pair : Array(pair.reversed())
                let x = direction * (dx > 0 ? 18 : -18)
                let stops: [Int: PanoramaShiftPosition] = [0: .init(x: -x), 1: .init(x: x)]
                for (bindings, hints) in [(PanoramaAxisBindings(), [:]), (row, [:]), (row, stops)] {
                    let plan = try PanoramaEngine().analyze(urls: urls, shiftHints: hints, axisBindings: bindings)
                    XCTAssertTrue(plan.isRegistered)
                    XCTAssertFalse(plan.manuallyPlaced)
                    XCTAssertNil(plan.warps)
                    XCTAssertNotNil(plan.preview)
                    XCTAssertEqual(plan.origins[1].x - plan.origins[0].x, dx * direction, accuracy: 6)
                    XCTAssertEqual(plan.origins[1].y - plan.origins[0].y, dy * direction, accuracy: 6)
                }
            }
        }
    }
}
