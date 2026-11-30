import CoreImage
import ImageIO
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
    func testPanoramaImportLegacyMigrationAndSourceOnlyWriteback() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:dir)}
        let scene=CIImage(color:.gray).cropped(to:CGRect(x:0,y:0,width:128,height:64))
        let context=CIContext(), plain=dir.appendingPathComponent("pano-in-name-only.tiff")
        try context.writeTIFFRepresentation(of:scene,to:plain,format:.RGBA16,colorSpace:PanoramaEngine.linearSpace)
        let cg=try XCTUnwrap(context.createCGImage(scene,from:scene.extent))
        let plan=try PanoramaEngine().singlePhoto(PanoramaSource(url:plain))
        var manifest=PanoramaManifest(plan:plan)
        let single=dir.appendingPathComponent("lcc.dng")
        try LinearDNGWriter.write(image:scene,context:context,to:single,manifest:manifest.encoded())
        manifest.frames.append(manifest.frames[0]);manifest.weights.append(manifest.weights[0]);manifest.exposureGains=nil
        let db=try Catalog.create(at:dir.appendingPathComponent("test.photonslibrary"))
        var panoramas:[URL]=[]
        for kind in ["old","xmp","exif"] {
            let url=dir.appendingPathComponent(kind+".tiff")
            let metadata=CGImageMetadataCreateMutable()
            CGImageMetadataRegisterNamespaceForPrefix(metadata,"https://photons.app/ns/panorama/1.0/" as CFString,"photonsPano" as CFString,nil)
            var props:[CFString:Any]=[:]
            switch kind {
            case "old":
                CGImageMetadataSetValueWithPath(metadata,nil,"photonsPano:Manifest" as CFString,PanoramaMetadataPacket.string(try manifest.encoded()) as CFString)
            case "xmp":CGImageMetadataSetValueWithPath(metadata,nil,"photonsPano:ImageType" as CFString,"Panorama" as CFString)
            default:props[kCGImagePropertyExifDictionary]=[kCGImagePropertyExifUserComment:"Photons Panorama"]
            }
            let writer=try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL,"public.tiff" as CFString,1,nil))
            CGImageDestinationAddImageAndMetadata(writer,cg,metadata,props as CFDictionary)
            XCTAssertTrue(CGImageDestinationFinalize(writer))
            panoramas.append(url)
        }
        _=try ImportService(catalog:db).run(sources:panoramas+[plain,single],options:.init(mode:.reference))
        let all=try db.assets(), expected=Set(all.filter {["old.tiff","xmp.tiff","exif.tiff"].contains($0.filename)}.map(\.id))
        XCTAssertEqual(expected.count,3)
        XCTAssertEqual(try db.panoramaIDs(in:all.map(\.id)),expected)
        let library=CapturePositionLibrary(catalog:db,sources:[])
        let proposed=panoramas.map {($0,CGPoint(x:20,y:10))}
        XCTAssertNil(try CapturePositionWriteback(library:library,positions:proposed))
        try XCTUnwrap(CapturePositionWriteback(library:library,positions:proposed+[(plain,.zero)])).save()
        XCTAssertEqual(try library.annotation(plain)?.shiftXMM,0)
        for id in expected {
            let original=try db.captureAnnotation(for:id)
            var gear=original
            gear.bodyID="alpa12XY";gear.bodyName="Alpa 12 XY";gear.lensID="lens";gear.lensName="43 XL"
            gear.swingDegrees=2;gear.tiltDegrees=0
            try db.saveCaptureAnnotation(gear,replacing:original)
            var invalid=gear;invalid.shiftYMM=0
            XCTAssertThrowsError(try db.saveCaptureAnnotation(invalid,replacing:gear))
            XCTAssertEqual(try db.captureAnnotation(for:id),gear)
        }
        // Restore a v9 schema and take the originals offline before reopening.
        try db.dbQueue.write { connection in
            try connection.execute(sql:"ALTER TABLE asset_metadata DROP COLUMN is_photons_panorama")
            try connection.execute(sql:"DELETE FROM grdb_migrations WHERE identifier='v10'")
            try connection.execute(sql:"PRAGMA user_version=9")
        }
        for url in panoramas {try FileManager.default.removeItem(at:url)}
        let reopened=try Catalog.open(at:db.layout.packageURL)
        XCTAssertEqual(try reopened.panoramaIDs(in:all.map(\.id)),expected)
    }

    func testWritebackRequiresConsentAndIsAtomicOnConflict() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:dir)}
        let urls=["a.tiff","b.tiff"].map {dir.appendingPathComponent($0)}
        for (i,url) in urls.enumerated() {
            try CIContext().writeTIFFRepresentation(of:CIImage(color:.gray).cropped(to:CGRect(x:0,y:0,width:30+i,height:30)),
                to:url,format:.RGBA16,colorSpace:CGColorSpace(name:CGColorSpace.extendedLinearSRGB)!)
        }
        let db=try Catalog.create(at:dir.appendingPathComponent("test.photonslibrary"))
        _=try ImportService(catalog:db).run(sources:urls,options:.init(mode:.reference))
        let library=CapturePositionLibrary(catalog:db,sources:[])
        let positions=Array(zip(urls,[CGPoint(x:0,y:8),CGPoint(x:7,y:2)]))
        let first=try XCTUnwrap(library.annotation(urls[0]))
        let second=try XCTUnwrap(library.annotation(urls[1]))
        let stale=try XCTUnwrap(CapturePositionWriteback(library:library,positions:positions))
        XCTAssertNil(try db.captureAnnotation(for:first.assetID).shiftXMM)
        var manual=second
        manual.shiftYMM=2;manual.tiltDegrees=1
        try db.saveCaptureAnnotation(manual,replacing:second)
        XCTAssertThrowsError(try stale.save())
        XCTAssertNil(try db.captureAnnotation(for:first.assetID).shiftXMM)
        try XCTUnwrap(CapturePositionWriteback(library:library,positions:positions)).save()
        let one=try db.captureAnnotation(for:first.assetID), two=try db.captureAnnotation(for:second.assetID)
        XCTAssertEqual(one.shiftXMM,0);XCTAssertEqual(one.shiftXSolved,true)
        XCTAssertEqual(two.shiftXSolved,true);XCTAssertNil(two.shiftYSolved);XCTAssertEqual(two.tiltDegrees,1)
    }
}
