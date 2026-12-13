import XCTest
@testable import PhotonsPanorama

final class DNGExportProgressTests: XCTestCase {
    func testFirstOpaqueRenderShowsActivityAndSlowerBatchesKeepTheirCredit() {
        var now = 0.0, events = [Double?]()
        let work = DNGExportProgress(outputPixels:100_000_000, workers:12, clock:{ now }) { _, value in
            events.append(value)
        }
        work.reading(0, total:1)
        now = 0.04
        work.developing(0, total:1, fraction:0.15)
        XCTAssertEqual(events, [nil,nil])
        now = 4
        work.developing(0, total:1, fraction:1)
        work.encoding()
        let start = events.last!!
        now = 6
        work.wroteTiles(10, 100)
        XCTAssertGreaterThan(events.last!!, start)
    }

    func testDecodeShareAndTileEstimateFollowMeasuredDurations() {
        func run(decode: Double, workers: Int, encode: Double) -> [Double] {
            var now = 0.0, fractions = [Double]()
            let work = DNGExportProgress(outputPixels:100_000_000, workers:workers, clock:{ now }) { _, fraction in
                if let fraction { fractions.append(fraction) }
            }
            work.reading(0, total:1)
            XCTAssertTrue(fractions.isEmpty)
            now = decode / 4
            work.developing(0, total:1, fraction:0.25, correcting:true)
            now = decode
            work.developing(0, total:1, fraction:1)
            work.scanning()
            work.preview()
            work.encoding()
            now += encode * 0.5
            work.wroteTiles(50, 100)
            now += encode * 0.5
            work.wroteTiles(100, 100)
            work.syncing()
            work.saved()
            XCTAssertEqual(fractions, fractions.sorted())
            XCTAssertEqual(Array(fractions.suffix(3)), [0.92, 0.93, 0.94])
            return fractions
        }
        let fast = run(decode:0.7, workers:12, encode:2)
        XCTAssertLessThan(fast[1], run(decode:3.8, workers:12, encode:2)[1])
        XCTAssertGreaterThan(fast[1], run(decode:0.7, workers:1, encode:14)[1])
        XCTAssertEqual(fast[5], 0.93 * 1.7 / 2.7, accuracy:0.001)
    }
}
