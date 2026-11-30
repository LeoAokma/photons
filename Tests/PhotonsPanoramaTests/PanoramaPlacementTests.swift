import XCTest
import CoreImage
@testable import PhotonsPanorama

final class PanoramaPlacementTests: XCTestCase {
    func testNineFramesRetainRigidPiecesAndSnapBackToTheNarrowSeam() throws {
        guard let directory = ProcessInfo.processInfo.environment["PHOTONS_NYC_BINDINGS_DIR"] else { throw XCTSkip("Field RAWs required") }
        let urls = (1194...1202).reversed().map { URL(fileURLWithPath: directory).appendingPathComponent(String(format:"B%07d.3FR",$0)) }
        guard urls.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else { throw XCTSkip("Field sequence unavailable") }
        var bindings = PanoramaAxisBindings()
        for i in [0,3,6] { bindings.bind(Set(i...i+2),on:.row) }
        let session = try PanoramaPlacementSession(urls: urls, bindings: bindings, hints: [:], sensor: nil)
        var layout = session.initial
        XCTAssertEqual(layout.pieces, [[0,1,2,3,4,5],[6,7,8]])
        XCTAssertEqual(session.thumbnails.count, 9)
        layout.move(member:7,by:CGSize(width:190,height:-100))
        for i in layout.origins.indices {
            XCTAssertEqual(layout.origins[i].x-session.initial.origins[i].x, i<6 ? 0 : 190, accuracy: 0.001)
            XCTAssertEqual(layout.origins[i].y-session.initial.origins[i].y, i<6 ? 0 : -100, accuracy: 0.001)
        }
        XCTAssertTrue(layout.needsManualReview)
        XCTAssertThrowsError(try session.apply(layout))
        let snapped = try XCTUnwrap(session.snap(layout,moving:7,radius:235))
        XCTAssertEqual(snapped.pieces, [Array(0..<9)])
        let plan = try session.apply(snapped)
        XCTAssertEqual(plan.size, CGSize(width:25055,height:20990))
        XCTAssertEqual(plan.lowConfidenceSeams.count, 1)
        XCTAssertFalse(plan.manuallyPlaced)
        let manual = try session.apply(layout,acceptManual:true)
        XCTAssertTrue(manual.manuallyPlaced)
        XCTAssertEqual(try PanoramaSnapshot(plan:manual).plan().origins, manual.origins)
        XCTAssertEqual(PanoramaManifest(plan:manual).manuallyPlaced, true)
    }
}
