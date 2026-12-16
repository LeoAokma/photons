import XCTest
import PhotonsCore
@testable import PhotonsUI

/// 629 — duplicating a mask within the same document: fresh identity, same geometry and
/// adjustments, one history row, the copy selected, and the 12-mask cap respected.
@MainActor
final class MaskDuplicate629Tests: XCTestCase {

    func testDuplicateMaskCopiesValuesWithFreshIDsAndOneSnapshot() throws {
        let session = CatalogSession()
        let m = try XCTUnwrap(session.addMask(kind: .radialGradient))
        session.setMaskLevel(m.id, .opacity, 0.7, commit: true)
        session.setMaskAdjustment(m.id, .exposure, 1.0, commit: true)
        let before = session.history.count
        let orig = session.edit.masks[0]

        let copy = try XCTUnwrap(session.duplicateMask(m.id))

        XCTAssertEqual(session.edit.masks.count, 2)
        XCTAssertNotEqual(copy.id, orig.id)
        XCTAssertEqual(copy.components.count, orig.components.count)
        for (new, old) in zip(copy.components, orig.components) {
            XCTAssertNotEqual(new.id, old.id)
        }
        XCTAssertEqual(copy.components.map(\.shape), orig.components.map(\.shape))
        XCTAssertEqual(copy.opacity, orig.opacity)
        XCTAssertEqual(copy.refine, orig.refine)
        XCTAssertEqual(copy.feather, orig.feather)
        XCTAssertEqual(copy.invert, orig.invert)
        XCTAssertEqual(copy.adjustments, orig.adjustments)
        XCTAssertEqual(copy.name, orig.name + " 副本")
        XCTAssertEqual(session.history.count, before + 1)
        XCTAssertEqual(session.selectedMaskID, copy.id)
    }

    func testDuplicateAtTheTwelveMaskCapReturnsNilAndChangesNothing() throws {
        let session = CatalogSession()
        for _ in 0..<Mask.maxCount {
            XCTAssertNotNil(session.addMask(kind: .radialGradient))
        }
        XCTAssertEqual(session.edit.masks.count, Mask.maxCount)
        let before = session.history.count
        let target = session.edit.masks[0].id

        XCTAssertNil(session.duplicateMask(target))
        XCTAssertEqual(session.edit.masks.count, Mask.maxCount)
        XCTAssertEqual(session.history.count, before)
    }
}
