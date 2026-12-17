import XCTest
import os
@testable import PhotonsCore

final class PhotonsLog650Tests: XCTestCase {
    func testSubsystemAndCategories() {
        XCTAssertEqual(PhotonsLog.subsystem, "com.nousresearch.photons")

        let rawValues = PhotonsLog.Category.allCases.map(\.rawValue)
        XCTAssertEqual(rawValues, ["decode", "render", "catalog", "export", "ui", "auto"])
        XCTAssertTrue(rawValues.allSatisfy { $0 == $0.lowercased() })
        XCTAssertEqual(Set(rawValues).count, rawValues.count)

        let logger: Logger = PhotonsLog.logger(.render)
        _ = logger
        _ = PhotonsLog.decode
        _ = PhotonsLog.render
        _ = PhotonsLog.catalog
        _ = PhotonsLog.export
        _ = PhotonsLog.ui
        _ = PhotonsLog.auto
    }
}
