import XCTest
import PhotonsCore
@testable import PhotonsUI

/// 634 — adding/removing components on an existing mask, and the component list's blend op.
@MainActor
final class MaskAddComponent634Tests: XCTestCase {

    func testAddComponentAppendsWithDefaultsAndOneHistoryRow() throws {
        let session = CatalogSession()
        let mask = try XCTUnwrap(session.addMask(kind: .radialGradient))
        let depth = session.history.count
        let oldKey = session.edit.maskSelectionMaterial
        let oldID = mask.components[0].id

        let idx = try XCTUnwrap(session.addMaskComponent(mask.id, kind: .luminanceRange))
        XCTAssertEqual(idx, 1)
        let maskNow = try XCTUnwrap(session.edit.masks.first(where: { $0.id == mask.id }))
        XCTAssertEqual(maskNow.components.count, 2)
        let added = maskNow.components[1]
        XCTAssertEqual(added.op, .add)
        XCTAssertFalse(added.invert)
        XCTAssertNotEqual(added.id, oldID)
        if case .luminanceRange = added.shape {
            // expected shape family
        } else {
            XCTFail("added component should be a luminance-range shape, got \(added.shape)")
        }
        XCTAssertNotEqual(session.edit.maskSelectionMaterial, oldKey)
        XCTAssertEqual(session.history.count, depth + 1)
    }

    func testRemoveComponentRefusesToEmptyTheMask() throws {
        let session = CatalogSession()
        let mask = try XCTUnwrap(session.addMask(kind: .radialGradient))
        let depth = session.history.count

        XCTAssertFalse(session.removeMaskComponent(mask.id, at: 0))
        XCTAssertEqual(session.edit.masks[0].components.count, 1)
        XCTAssertEqual(session.history.count, depth)

        _ = try XCTUnwrap(session.addMaskComponent(mask.id, kind: .radialGradient))
        XCTAssertEqual(session.edit.masks[0].components.count, 2)
        let beforeRemove = session.history.count
        XCTAssertTrue(session.removeMaskComponent(mask.id, at: 1))
        XCTAssertEqual(session.edit.masks[0].components.count, 1)
        XCTAssertEqual(session.history.count, beforeRemove + 1)
    }

    func testCombineOpOnSecondComponentPersists() throws {
        let session = CatalogSession()
        let mask = try XCTUnwrap(session.addMask(kind: .radialGradient))
        _ = try XCTUnwrap(session.addMaskComponent(mask.id, kind: .radialGradient))
        let oldSelectionKey = session.edit.masks[0].selectionKey
        let oldMaterial = session.edit.maskSelectionMaterial

        XCTAssertTrue(session.setMaskCombineOp(mask.id, component: 1, .subtract))
        XCTAssertEqual(session.edit.masks[0].components[1].op, .subtract)
        XCTAssertNotEqual(session.edit.masks[0].selectionKey, oldSelectionKey)
        XCTAssertNotEqual(session.edit.maskSelectionMaterial, oldMaterial)
    }
}
