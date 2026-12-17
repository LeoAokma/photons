import XCTest
@testable import PhotonsCore

/// 642 — the export/CLI decode-scale ladder gained 0.375 and 0.75, and its one implementation lives
/// in `DecodeScaleLadder`. A 6000 px export of a 60 MP (9504 px) frame asks for 0.75 instead of a
/// full-scale decode: 0.75² = 56 % of the pixels.
final class DecodeScaleLadder642Tests: XCTestCase {

    func testBoundariesAndMonotonicity() {
        let rungs = DecodeScaleLadder.rungs
        XCTAssertEqual(rungs, rungs.sorted(), "rungs must be strictly increasing")
        XCTAssertEqual(Set(rungs).count, rungs.count, "rungs must be unique")
        for rung in rungs {
            XCTAssertGreaterThan(rung, 0)
            XCTAssertLessThanOrEqual(rung, 1.0)
        }

        let cases: [(Double, Float)] = [
            (0, 0.0625),
            (0.0625, 0.0625),
            (0.0626, 0.125),
            (0.13, 0.25),
            (0.26, 0.375),
            (0.4, 0.5),
            (0.51, 0.75),
            (0.76, 1.0),
            (1.0, 1.0),
            (1.5, 1.0),
        ]
        for (target, expected) in cases {
            XCTAssertEqual(DecodeScaleLadder.rung(atLeast: target), expected, accuracy: 1e-6,
                           "target \(target) must take rung \(expected)")
        }

        var previous = DecodeScaleLadder.rung(atLeast: 0)
        for i in 0..<200 {
            let target = Double(i) / 199.0
            let rung = DecodeScaleLadder.rung(atLeast: target)
            XCTAssertGreaterThanOrEqual(rung, Float(target) - 1e-6,
                                        "rung \(rung) must cover target \(target)")
            XCTAssertGreaterThanOrEqual(rung, previous,
                                        "rung must be non-decreasing at target \(target)")
            previous = rung
        }
    }

    func testSixtyMegapixelSixThousandPixelExportUsesThreeQuarter() {
        let target = 6000.0 / 9504.0
        // Old five-rung ladder [0.0625, 0.125, 0.25, 0.5, 1.0] picked 1.0 for this target (full
        // decode, ~482 MB); 0.75 decodes 0.75² = 56 % of the pixels.
        XCTAssertEqual(DecodeScaleLadder.rung(atLeast: target), 0.75, accuracy: 1e-6)
    }
}
