import XCTest

final class RemainingLogs656Tests: XCTestCase {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private func source(_ relativePath: String) throws -> String {
        let url = Self.repoRoot.appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    func testUIAndInspectorUsePhotonsLog() throws {
        let paths = [
            "Sources/PhotonsUI/BrowserPaneController.swift",
            "Sources/PhotonsUI/AssetGridController.swift",
            "Sources/PhotonsUI/InspectorView.swift",
        ]
        for path in paths {
            let text = try source(path)
            XCTAssertFalse(text.contains("FileHandle.standardError"), "\(path) still writes to stderr")
            XCTAssertFalse(text.contains("print("), "\(path) still calls print(")
            XCTAssertTrue(text.contains("PhotonsLog."), "\(path) does not use PhotonsLog")
        }
    }

    func testCatalogAndCoreUsePhotonsLog() throws {
        let thumbnailPath = "Sources/PhotonsCatalog/ThumbnailService.swift"
        let thumbnail = try source(thumbnailPath)
        XCTAssertFalse(thumbnail.contains("FileHandle.standardError"), "\(thumbnailPath) still writes to stderr")
        XCTAssertTrue(thumbnail.contains("PhotonsLog."), "\(thumbnailPath) does not use PhotonsLog")

        let dngPath = "Sources/PhotonsCore/DNGXMP.swift"
        let dng = try source(dngPath)
        XCTAssertFalse(dng.contains("NSLog("), "\(dngPath) still calls NSLog(")
        XCTAssertTrue(dng.contains("PhotonsLog."), "\(dngPath) does not use PhotonsLog")
    }
}
