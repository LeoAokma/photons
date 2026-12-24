import XCTest
import CoreImage
import ImageIO
@testable import PhotonsPanorama

final class PanoramaProvenanceTests:XCTestCase {
    func testMetadataPacketReadsLegacyAndBoundsCompressedOutput() throws {
        let data=Data(repeating:65,count:2_000_000)
        let packet=PanoramaMetadataPacket.string(data)
        XCTAssertTrue(packet.hasPrefix("deflate:"))
        XCTAssertLessThan(packet.utf8.count,20_000)
        XCTAssertEqual(PanoramaMetadataPacket.data(packet),data)
        XCTAssertEqual(PanoramaMetadataPacket.data(data.base64EncodedString()),data)
        XCTAssertNil(PanoramaMetadataPacket.data(packet.replacingOccurrences(of:"deflate:2000000:",with:"deflate:10:")))
        XCTAssertNil(PanoramaMetadataPacket.data("deflate:999999999:AAAA"))
        XCTAssertNil(PanoramaMetadataPacket.data("deflate:4:broken"))
    }
    func fixture(_ folder:URL) throws->PanoramaPlan {
        let url=folder.appendingPathComponent("B002.tiff")
        let image=CIImage(color:CIColor(red:0.3,green:0.2,blue:0.1)).cropped(to:CGRect(x:0,y:0,width:64,height:32))
        let context=CIContext()
        try context.writeTIFFRepresentation(of:image,to:url,format:.RGBA16,colorSpace:PanoramaEngine.linearSpace)
        let source=try PanoramaSource(url:url)
        return PanoramaPlan(sources:[source,source],origins:[.zero,CGPoint(x:32,y:0)],size:CGSize(width:96,height:32),registrationScores:[1,1],whiteBalance:nil,
            gains:[1,1],ownership:[0,1],maskWidth:2,maskHeight:1,optical:.init(center:nil,confidence:0,explanation:"",occludedEdges:[]),options:.init(),previewScale:1,previewImages:[image,image],preview:nil)
    }
    func testUncoveredCellsYieldAnInsetEditableRectangle() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var plan = try fixture(folder)
        plan.maskWidth = 12
        plan.maskHeight = 8
        plan.ownership = Array(repeating: 0, count: 96)
        XCTAssertNil(PanoramaCoverage.measure(plan))
        for y in 0..<3 { for x in 0..<4 { plan.ownership[y * 12 + x] = -1 } }
        let coverage = try XCTUnwrap(PanoramaCoverage.measure(plan))
        XCTAssertEqual(coverage.missingFraction, 12.0 / 96.0, accuracy: 1e-8)
        let crop = try XCTUnwrap(coverage.editableCrop)
        XCTAssertEqual(crop.left, 5.0 / 12.0, accuracy: 1e-8)
        XCTAssertEqual(crop.top, 0)
        XCTAssertEqual(crop.bottom, 1)
        // Only the cell centers are known to be covered at the outer canvas edges.
        XCTAssertEqual(coverage.nativeCrop, CGRect(x: 40, y: 2, width: 52, height: 28))
        plan.ownership = Array(repeating: -1, count: 96)
        XCTAssertNil(PanoramaCoverage.measure(plan)?.editableCrop)
    }

    func testCoveragePreviewCropsTheTopInsideLCCAndRestoresTheOriginal() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = PanoramaEngine()
        var plan = try fixture(folder)
        plan.maskWidth = 12
        plan.maskHeight = 8
        plan.ownership = (0..<96).map { $0 < 24 ? -1 : ($0 % 12 < 6 ? 0 : 1) }
        let lccRect = CGRect(x: 8, y: 4, width: 80, height: 24)
        plan.lccState = PanoramaLCCState(profileID: UUID(), profileName: "fixture", offsetMM: .zero,
            gainImages: plan.previewImages, usesFixedDecode: [false, false], complete: true, coveredFraction: 1,
            suggestedCropRect: lccRect, cropRect: lccRect, footprintRects: [],
            sensor: SensorSize(width: 43.8, height: 32.9, source: "fixture"), exposureEV: 0, protectHighlights: false)
        engine.renderPreview(&plan)
        XCTAssertEqual(plan.coverage?.nativeCrop, CGRect(x: 8, y: 12, width: 80, height: 16))
        let full = try XCTUnwrap(plan.previewImage(cropUncovered: false))
        let crop = try XCTUnwrap(plan.previewImage(cropUncovered: true))
        XCTAssertTrue(plan.previewImage(cropUncovered: true) === crop)
        XCTAssertTrue(plan.previewImage(cropUncovered: false) === full)
        XCTAssertEqual(plan.outputSize(cropUncovered: false), lccRect.size)
        XCTAssertEqual(plan.outputSize(cropUncovered: true), CGSize(width: 80, height: 16))
        XCTAssertEqual(full.height, 24)
        XCTAssertEqual(crop.height, 16)
        XCTAssertEqual(crop.width, 80)
        XCTAssertEqual(crop.bitsPerComponent, 16)
        XCTAssertTrue(crop.bitmapInfo.contains(.floatComponents))
        func alpha(_ image: CGImage) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: image.width * image.height)
            let input = CIImage(cgImage: image)
            engine.context.render(input, toBitmap: &bytes, rowBytes: image.width, bounds: input.extent, format: .A8, colorSpace: nil)
            return bytes
        }
        XCTAssertTrue(alpha(full).contains(0))
        XCTAssertFalse(alpha(crop).contains(0))
        let export = plan.applyingCoverageCrop(true)
        XCTAssertEqual(export.outputSize, CGSize(width: 80, height: 16))
        XCTAssertEqual(export.applyingCoverageCrop(false).outputRect, lccRect)
        XCTAssertEqual(plan.outputRect, lccRect)
        var snapshot = try PanoramaSnapshot(plan: export)
        let restored = try JSONDecoder().decode(PanoramaSnapshot.self, from: JSONEncoder().encode(snapshot)).plan()
        XCTAssertEqual(restored.outputRect, export.outputRect)
        let manifest = PanoramaManifest(plan: restored)
        XCTAssertNil(manifest.initialCrop)
        XCTAssertEqual(manifest.canvasPoint(u: 0, v: 0).y, 12.0 / 32, accuracy: 1e-8)
        XCTAssertEqual(manifest.canvasPoint(u: 1, v: 1).y, 28.0 / 32, accuracy: 1e-8)
        let scaled = try engine.renderComposite(restored, outputLongEdge: 43)
        XCTAssertEqual(scaled.extent, CGRect(x: 0, y: 0, width: 43, height: 9))
        let cg = try XCTUnwrap(engine.context.createCGImage(scaled, from: scaled.extent))
        XCTAssertFalse(alpha(cg).contains(0))
        snapshot.coverageCrop = CGRect(x: 8, y: 0, width: 80, height: 16)
        XCTAssertThrowsError(try snapshot.plan(), "An output crop must stay inside the LCC crop")
        snapshot.coverageCrop = nil
        XCTAssertEqual(try snapshot.plan().outputRect, lccRect)

        plan.ownership = Array(repeating: 0, count: 96)
        engine.renderPreview(&plan)
        XCTAssertNil(plan.coverage)
        XCTAssertTrue(plan.previewImage(cropUncovered: true) === plan.preview)
        XCTAssertEqual(plan.outputSize(cropUncovered: true), lccRect.size)
    }

    func testRealFourFrameCoverage() throws {
        guard let path = ProcessInfo.processInfo.environment["PHOTONS_NYC_COVERAGE"] else {
            throw XCTSkip("Set PHOTONS_NYC_COVERAGE to the directory containing 1168–1171")
        }
        let urls = (1168...1171).map { URL(fileURLWithPath: path).appendingPathComponent(String(format: "B%07d.3FR", $0)) }
        let engine = PanoramaEngine(), plan = try engine.analyze(urls: urls)
        let coverage = try XCTUnwrap(plan.coverage), crop = try XCTUnwrap(coverage.editableCrop)
        let preview = try XCTUnwrap(plan.previewImage(cropUncovered: true))
        XCTAssertFalse(preview === plan.preview)
        var previewAlpha = [UInt8](repeating: 0, count: preview.width * preview.height)
        let previewImage = CIImage(cgImage: preview)
        engine.context.render(previewImage, toBitmap: &previewAlpha, rowBytes: preview.width,
                              bounds: previewImage.extent, format: .A8, colorSpace: nil)
        XCTAssertFalse(previewAlpha.contains(0))
        let image = try engine.renderComposite(plan, outputLongEdge: 1200)
        let w = Int(image.extent.width), h = Int(image.extent.height)
        var alpha = [UInt8](repeating: 0, count: w * h)
        CIContext().render(image, toBitmap: &alpha, rowBytes: w, bounds: image.extent, format: .A8, colorSpace: nil)
        XCTAssertTrue(alpha.contains(0))
        for y in Int(ceil(crop.top * Double(h)))..<Int(floor(crop.bottom * Double(h))) {
            let start = y * w + Int(ceil(crop.left * Double(w))), end = y * w + Int(floor(crop.right * Double(w)))
            XCTAssertFalse(alpha[start..<end].contains(0), "Empty pixels inside crop on row \(y)")
        }
        print("NYC_COVERAGE canvas=\(plan.size) missing=\(coverage.missingFraction) crop=\(crop) raster=\(w)x\(h)")
    }

    func testProjectiveGeometrySurvivesWorkerAndDNGMetadata() throws {
        let folder=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:folder)}
        var plan=try fixture(folder)
        plan.registrationMode = .perspective
        plan.warps=[.identity,PanoramaTransform([0.95,0.04,32,0,0.95,0.8,0.0003,0,1])]
        let manifest=PanoramaManifest(plan:plan,offsetMM:CGPoint(x:2,y:3),sensor:.init(width:43.8,height:32.9,source:"test"))
        try manifest.validate()
        XCTAssertEqual(manifest.version,2)
        let snapshot=try JSONDecoder().decode(PanoramaSnapshot.self,from:JSONEncoder().encode(PanoramaSnapshot(plan:plan)))
        let frozen=try snapshot.plan()
        XCTAssertEqual(frozen.warps,plan.warps)
        XCTAssertEqual(frozen.registrationMode,.perspective)
        XCTAssertEqual(PanoramaManifest(plan:frozen).registrationMode,.perspective)
        let p=CGPoint(x:0.3,y:0.4)
        let warp=try XCTUnwrap(manifest.frames[1].imageToCanvas)
        let canvas=warp.point(p)
        let restored=try XCTUnwrap(warp.inverse).point(canvas)
        XCTAssertEqual(restored.x,p.x,accuracy:0.000001)
        XCTAssertEqual(restored.y,p.y,accuracy:0.000001)
        XCTAssertEqual(try XCTUnwrap(manifest.frames[1].sensorRect).width,64.0/96.0,accuracy:1e-12)
        let image=try PanoramaEngine().renderComposite(frozen),url=folder.appendingPathComponent("projective.dng")
        try LinearDNGWriter.write(image:image,context:CIContext(),to:url,manifest:manifest.encoded())
        let read=try XCTUnwrap(PanoramaManifest.read(from:url))
        XCTAssertEqual(read.version,2)
        XCTAssertEqual(read.frames[1].imageToCanvas,warp)
        XCTAssertEqual(read.frames[1].sensorRect,manifest.frames[1].sensorRect)
        XCTAssertEqual(read.registrationMode,.perspective)
    }

    func testLegacySnapshotRetainsShiftModelEvenWithProjectiveFallback() throws {
        let folder=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:folder)}
        for projective in [false,true] {
            var plan=try fixture(folder)
            if projective {plan.warps=[.identity,.translation(CGPoint(x:32,y:0))]}
            let data=try JSONEncoder().encode(PanoramaSnapshot(plan:plan))
            var legacy=try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any])
            legacy.removeValue(forKey:"registrationMode")
            let snapshot=try JSONDecoder().decode(PanoramaSnapshot.self,from:JSONSerialization.data(withJSONObject:legacy))
            let restored=try snapshot.plan()
            XCTAssertEqual(restored.registrationMode,.shift)
            XCTAssertEqual(restored.warps,plan.warps)
        }
    }

    func testRejectsUnsafeRestoredAndDirectPlanGeometry() throws {
        let folder=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:folder)}
        var plan=try fixture(folder)
        plan.registrationMode = .perspective
        plan.warps=[.identity,PanoramaTransform([1,0,0,0,1,0,-0.03,0,1])]
        let snapshot=try JSONDecoder().decode(PanoramaSnapshot.self,from:JSONEncoder().encode(PanoramaSnapshot(plan:plan)))
        XCTAssertThrowsError(try snapshot.plan())
        XCTAssertThrowsError(try PanoramaEngine().update(plan,options:plan.options))
        XCTAssertThrowsError(try PanoramaEngine().renderComposite(plan))
        XCTAssertThrowsError(try PanoramaManifest(plan:plan).validate())
    }

    func testDNGThumbnailManifestAndSnapshotRoundTrip() throws {
        let folder=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:folder)}
        let plan=try fixture(folder)
        let manifest=PanoramaManifest(plan:plan,profileID:LCCLensProfile.builtInID,profileName:"43XL",offsetMM:CGPoint(x:2,y:3),sensor:.init(width:43.8,height:32.9,source:"test"))
        let snapshot=try JSONDecoder().decode(PanoramaSnapshot.self,from:JSONEncoder().encode(PanoramaSnapshot(plan:plan)))
        let frozen=try snapshot.plan();XCTAssertEqual(frozen.origins,plan.origins);XCTAssertEqual(frozen.ownership,plan.ownership)
        let engine=PanoramaEngine(),scene=try engine.renderComposite(frozen),url=folder.appendingPathComponent("result.dng")
        try LinearDNGWriter.write(image:scene,context:CIContext(),to:url,manifest:manifest.encoded())
        let source=try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL,nil))
        let thumb=CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageIfAbsent:false,kCGImageSourceThumbnailMaxPixelSize:512] as CFDictionary)
        XCTAssertNotNil(thumb,"A real embedded thumbnail must be readable without RAW development")
        let read=try XCTUnwrap(PanoramaManifest.read(from:url));XCTAssertEqual(read.frames.count,2)
        XCTAssertEqual(read.profileName,"43XL");XCTAssertFalse(read.correctionApplied)
        XCTAssertEqual(read.canvasPoint(u:0.75,v:0.5),manifest.canvasPoint(u:0.75,v:0.5))
        XCTAssertFalse(String(data:try read.encoded(),encoding:.utf8)!.contains(folder.path))
        XCTAssertEqual(PanoramaManifest.defaultName([URL(fileURLWithPath:"/a/B10.3FR"),URL(fileURLWithPath:"/b/B2.3FR")]),"B2_pano")
    }
}
