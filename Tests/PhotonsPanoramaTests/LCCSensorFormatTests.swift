import XCTest
import PhotonsPanorama

final class LCCSensorFormatTests: XCTestCase {
    let landscape = CGSize(width: 900, height: 600)
    let portrait = CGSize(width: 600, height: 900)

    func testAutomaticAndPresetGeometry() throws {
        var format = LCCSensorFormat()
        let recorded = SensorSize(width: 33, height: 44, source: "EXIF")
        XCTAssertEqual(format.sensor(recorded: recorded, pixels: portrait)?.width, 33)
        XCTAssertNil(format.sensor(recorded: nil, pixels: landscape))
        for (choice, width, height) in [(LCCSensorFormat.Choice.medium44, 43.8, 32.9), (.medium54, 54, 40), (.fullFrame, 36, 24)] {
            format.choice = choice
            XCTAssertEqual(format.sensor(recorded: recorded, pixels: landscape)?.width, width)
            XCTAssertEqual(format.sensor(recorded: nil, pixels: portrait)?.width, height)
        }
    }

    func testCustomGeometryAndInvalidInput() {
        var format = LCCSensorFormat()
        format.choice = .custom
        format.width = 48
        format.height = 36
        XCTAssertEqual(format.sensor(recorded: nil, pixels: portrait)?.height, 48)
        for invalid in [0, -1, .nan, .infinity, 100] {
            format.width = invalid
            XCTAssertFalse(format.valid)
            XCTAssertNil(format.sensor(recorded: nil, pixels: landscape))
        }
    }
}
