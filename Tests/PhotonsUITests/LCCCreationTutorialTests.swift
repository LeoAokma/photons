import XCTest
@testable import PhotonsWorkspaceUI

final class LCCCreationTutorialTests: XCTestCase {
    func testThreePagesKeepAllPlacementsOnTheSecondPage() {
        var guide = LCCCreationWalkthrough()
        XCTAssertEqual(guide.page, 1)
        guide.next()
        for count in 0...3 {
            XCTAssertEqual(guide.page, 2)
            XCTAssertEqual(guide.revealed, count)
            guide.next()
        }
        XCTAssertEqual(guide.page, 3)
        guide.back()
        XCTAssertEqual(guide.revealed, 3)
        for _ in 0..<4 { guide.back() }
        XCTAssertEqual(guide.page, 1)
        XCTAssertEqual(guide.revealed, 0)
    }

    func testFactoryExampleUsesTwelveRealImagesAndUprightCoordinates() throws {
        let e = try LCCCreationExample()
        XCTAssertEqual(e.plates.count, 12)
        XCTAssertEqual(e.bytes, 7_520_430)
        XCTAssertEqual(e.xs, [-25, 0, 25])
        XCTAssertEqual(e.ys, [45, 20, 0, -25])
        XCTAssertEqual(e.examples.map(\.position), [.zero, CGPoint(x:-25,y:45), CGPoint(x:25,y:0)])
        XCTAssertTrue(e.plates.allSatisfy { $0.image.width > 100 && $0.image.height > 100 })
        XCTAssertEqual(e.falloff.width, e.redShift.width)
        let size = CGSize(width: e.bounds.width, height: e.bounds.height)
        let zero = e.displayRect(e.examples[0], size: size)
        let corner = e.displayRect(e.examples[1], size: size)
        XCTAssertEqual(corner.midX - zero.midX, -25, accuracy:0.001)
        XCTAssertEqual(corner.midY - zero.midY, -45, accuracy:0.001)
    }
}
