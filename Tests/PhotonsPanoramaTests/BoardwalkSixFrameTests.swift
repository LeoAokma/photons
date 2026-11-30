import XCTest
@testable import PhotonsPanorama

final class BoardwalkSixFrameTests: XCTestCase {
    func testAutomaticAndTwoBoundRowsCanRegisterTheSixFrames() throws {
        guard let directory = ProcessInfo.processInfo.environment["PHOTONS_NYC_BINDINGS_DIR"] else {
            throw XCTSkip("Set PHOTONS_NYC_BINDINGS_DIR to the field capture directory.")
        }
        let urls = (1197...1202).reversed().map {
            URL(fileURLWithPath: directory).appendingPathComponent(String(format: "B%07d.3FR", $0))
        }
        guard urls.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else { throw XCTSkip("Missing six-frame field set.") }
        var bound = PanoramaAxisBindings()
        bound.bind([0,1,2], on: .row)
        bound.bind([3,4,5], on: .row)
        for groups in [PanoramaAxisBindings(), bound] {
            let plan = try PanoramaEngine().analyze(urls: urls, axisBindings: groups)
            XCTAssertTrue(plan.isRegistered)
            XCTAssertTrue(plan.lowConfidenceSeams.isEmpty)
            XCTAssertNil(plan.warps)
            XCTAssertEqual(plan.sources.map(\.url), urls)
            XCTAssertEqual(plan.size.width, 25_000, accuracy: 180)
            XCTAssertEqual(plan.size.height, 12_500, accuracy: 150)
        }
    }
}
