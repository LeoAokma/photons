#if os(macOS)
import CoreImage
import XCTest
@testable import PhotonsCore

final class IIQBayerTests: XCTestCase {
    func testRealIQ4UnpacksWithoutPublishingPartialFiles() throws {
        guard let path = ProcessInfo.processInfo.environment["PHOTONS_TEST_IIQ"] else {
            throw XCTSkip("Set PHOTONS_TEST_IIQ to the IQ4 150MP sample")
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dng = dir.appendingPathComponent("result.dng")
        try IIQBayer.convert(URL(fileURLWithPath: path), to: dng)
        XCTAssertEqual(CIRAWFilter(imageURL: dng)?.nativeSize, CGSize(width: 14204, height: 10652))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["result.dng"])
        let invalid = dir.appendingPathComponent("invalid.IIQ")
        try Data().write(to: invalid)
        let failed = dir.appendingPathComponent("failed.dng")
        XCTAssertThrowsError(try IIQBayer.convert(invalid, to: failed))
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: dir.path)), ["result.dng", "invalid.IIQ"])
    }
}
#endif
