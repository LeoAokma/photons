import XCTest
@testable import PhotonsPanorama

final class LCCBundledEdgeTests: XCTestCase {
    func test43XL2iExtremeShiftsUseTheUnobstructedPlate() throws {
        try verifyProfile("APO-Digitar 43XL + 2i", bottom: 1.7...2.5, top: 0.3...1.0)
    }

    func test60XL2iExtremeShiftsUseTheUnobstructedPlate() throws {
        try verifyProfile("APO-Digitar 60XL + 2i", bottom: 1.2...1.8, top: 0.15...0.7)
    }

    private func verifyProfile(_ name: String, bottom: ClosedRange<Double>, top: ClosedRange<Double>) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LCCProfileStore(directory: directory)
        try store.installBundledProfile()
        let summary = try XCTUnwrap(store.catalog().profiles.first { $0.name == name })
        let original = try store.load(summary.id)
        XCTAssertEqual(original.captures.count, 12)
        for rendered in [false, true] {
            var profile = original
            if rendered {
                for i in profile.captures.indices {
                    profile.captures[i].grid = try XCTUnwrap(original.captures[i].renderGrid)
                }
            }
            let saved = try XCTUnwrap(profile.measuredOverlapSelections)
            XCTAssertEqual(saved.count, 2)
            let field = try LCCCorrectionField(profile: profile, orientation: .landscape)
            var measured = profile
            measured.measuredOverlapSelections = nil
            let detected = try LCCCorrectionField(profile: measured, orientation: .landscape).measuredOverlapSelection()
            XCTAssertTrue(saved.contains(detected))
            XCTAssertEqual(field.measuredOverlapSelection(), detected)
            var control = profile
            control.captures.removeAll { $0.shiftY == 45 }
            let clean = try LCCCorrectionField(profile: control, orientation: .landscape)
            for x in [-25.0, 0, 25] {
                func sampler(_ y: Double) throws -> LCCSampler {
                    let capture = try XCTUnwrap(profile.captures.first { $0.shiftX == x && $0.shiftY == y })
                    return try XCTUnwrap(LCCSampler(capture))
                }
                for (y, peerY, side, range) in [(45.0, 20.0, LCCOverlapEdge.Side.bottom, bottom), (-25, 0, .top, top)] {
                    let plate = try sampler(y), peer = try sampler(peerY)
                    let overlap = plate.capture.fieldRect.intersection(peer.capture.fieldRect)
                    let ratio = try XCTUnwrap(LCCOverlapEdge.exposureRatio(plate, to: peer, overlap: overlap))
                    let edge = try XCTUnwrap(LCCOverlapEdge(side: side, plate: plate, witness: peer,
                                                            overlap: overlap, exposureRatio: ratio))
                    XCTAssertTrue(range.contains(edge.depths[edge.depths.count / 2]), "\(name) at \(x), \(y)")
                    XCTAssertTrue(field.region.covers(plate.capture.fieldRect))
                }
                // At this optical coordinate the +20 mm plate sees light and the +45 mm plate sees the baffle.
                let p = CGPoint(x: x, y: 29)
                let actual = try XCTUnwrap(field.cameraGain(at: p))
                let expected = try XCTUnwrap(clean.cameraGain(at: p))
                for channel in 0..<4 {
                    XCTAssertEqual(log2(actual[channel] / expected[channel]), 0, accuracy: 0.015)
                }
            }
        }
    }
}
