import CoreImage
import XCTest
import PhotonsCatalog
import PhotonsPanorama
import PhotonsWorkspaceUI
@testable import PhotonsUI

@MainActor
final class CapturePositionLibraryTests: XCTestCase {
    func testPartialReadingReachesBothToolsInSelectionOrder() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        let url = dir.appendingPathComponent("source.tiff")
        try CIContext().writeTIFFRepresentation(of:CIImage(color:.gray).cropped(to:CGRect(x:0,y:0,width:100,height:80)),
            to:url,format:.RGBA16,colorSpace:CGColorSpace(name:CGColorSpace.extendedLinearSRGB)!)
        let db = try Catalog.create(at:dir.appendingPathComponent("test.photonslibrary"))
        let added = try ImportService(catalog:db).run(sources:[url],options:.init(mode:.reference))
        let id = try XCTUnwrap(added.addedAssetIDs.first)
        let before = try db.captureAnnotation(for:id)
        var note = before
        note.shiftYMM=0; note.bodyID="alpa12XY";note.bodyName="Alpa 12 XY"
        try db.saveCaptureAnnotation(note,replacing:before)
        let library = CapturePositionLibrary(catalog:db,sources:[(url,id)])
        let pano = PanoramaWindowModel(urls:[dir.appendingPathComponent("other.tiff"),url],library:library)
        XCTAssertNil(pano.shiftHints[0])
        XCTAssertEqual(pano.resolvedHints[1],.init(y:0))
        XCTAssertEqual(pano.cameraBody,.alpa12XY)
        let single = LCCWindowModel(urls:[url],library:library)
        single.scenes=[try PanoramaSource(url:url)]
        single.loadProfilePreview()
        for _ in 0..<300 where single.busy { try await Task.sleep(for:.milliseconds(20)) }
        XCTAssertNil(single.error)
        XCTAssertEqual(single.libraryReading,.init(y:0))
        XCTAssertFalse(single.positionConfirmed)
    }
}
