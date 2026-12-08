import XCTest
import AppKit
import CoreImage
import ImageIO
import PhotonsPanorama
import PhotonsLocalization
@testable import PhotonsUI

@MainActor
final class PanoramaPerspectiveTests:XCTestCase {
    private func waitUntilIdle(_ model:PanoramaWindowModel) async throws {
        let deadline=Date().addingTimeInterval(30)
        while model.busy && Date()<deadline {try await Task.sleep(nanoseconds:20_000_000)}
        XCTAssertFalse(model.busy,"Registration must finish or report failure")
    }
    // Same deterministic scene as the iPad perspective acceptance fixture, no private photos.
    private func fixtures(_ folder:URL,textured:Bool=true, perspective:Bool=true) throws->[URL] {
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let context=CIContext()
        return try (0..<2).map { n in
            let width=768,height=512,offset=n*220
            var pixels=[UInt8](repeating:255,count:width*height*4)
            for y in 0..<height {for x in 0..<width {
                let wx=x+offset,h=UInt32(truncatingIfNeeded:(wx/4) &* 73856093 ^ (y/4) &* 19349663)
                let checker=(wx/64+y/64)%2,noise=Int(h%67),i=(y*width+x)*4
                pixels[i]=textured ? UInt8(45+noise+checker*60):128
                pixels[i+1]=textured ? UInt8(45+noise+y*80/height):128
                pixels[i+2]=textured ? UInt8(45+noise+wx*60/1208):128
            }}
            let cg=try XCTUnwrap(CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:width*4,
                space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue),
                provider:CGDataProvider(data:Data(pixels) as CFData)!,decode:nil,shouldInterpolate:true,intent:.defaultIntent))
            var image=CIImage(cgImage:cg)
            if n==1 && textured && perspective {image=image.applyingFilter("CIPerspectiveTransform",parameters:[
                "inputTopLeft":CIVector(x:0,y:512),"inputTopRight":CIVector(x:768,y:498),
                "inputBottomLeft":CIVector(x:12,y:4),"inputBottomRight":CIVector(x:756,y:0)])}
            let url=folder.appendingPathComponent("frame-\(n).tiff")
            try context.writeTIFFRepresentation(of:image.cropped(to:CGRect(x:0,y:0,width:width,height:height)),to:url,
                format:.RGBA8,colorSpace:CGColorSpace(name:CGColorSpace.sRGB)!)
            return url
        }
    }
    func testMacBindingParticipatesInAlignmentAndInvalidatesPreviousExport() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = PanoramaWindowModel(urls: try fixtures(folder, perspective: false))
        model.axisBindings.bind([0,1], on: .row)
        model.prepare(mode: .shift)
        try await waitUntilIdle(model)
        let plan = try XCTUnwrap(model.plan)
        XCTAssertTrue(plan.isRegistered)
        XCTAssertEqual(plan.origins[1].x-plan.origins[0].x, 220, accuracy: 1)
        XCTAssertTrue(model.canStitch)
        model.axisBindings.remove([0,1], on: .row)
        XCTAssertTrue(model.alignmentNeedsUpdate)
        XCTAssertFalse(model.canStitch)
        model.axisBindings.bind([0,1], on: .row)
        XCTAssertTrue(model.canStitch)
    }

    func testMacPartialReadingDoesNotCreateAnAbsoluteReference() {
        let model = PanoramaWindowModel(urls: [])
        model.setShiftHint(index: 0, hint: .init(x: .negativeMaximum), asReference: true)
        XCTAssertNil(model.positionReference)
        XCTAssertNil(model.resolvedHints[0]?.y)
        XCTAssertFalse(model.alignmentNeedsUpdate)
        model.setShiftHint(index: 1, hint: .init(x: .positiveMaximum), asReference: false)
        XCTAssertTrue(model.alignmentNeedsUpdate)
        model.clearPosition(1)
        XCTAssertFalse(model.alignmentNeedsUpdate)
        model.setShiftHint(index: 0, hint: .init(x: .millimeters(4), y: .millimeters(5)), asReference: true)
        XCTAssertEqual(model.positionReference?.positionMM, CGPoint(x: 4, y: 5))
        model.clearPosition(0)
        XCTAssertNil(model.positionReference)
        XCTAssertTrue(model.resolvedHints.isEmpty)
    }

    func testDiagramUsesEachSavedAxisBeforeMatchingAndKeepsOverlappingPhotosSelectable() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pair = try fixtures(directory, textured: false)
        let urls = pair + pair
        let model = PanoramaWindowModel(urls: urls)
        model.sensorChoice = .medium44
        let plan = try PanoramaEngine().alignmentDraft(urls: urls, knownPositions: [:], sensorOverride: model.sensor,
                                                      message: "unmatched")
        model.plan = plan
        func diagram() -> PanoramaPositionOverview {
            PanoramaPositionOverview(plan: plan, sensor: model.sensor, reference: model.overviewReference,
                cameraBody: model.cameraBody, bodyOrientation: model.bodyOrientation, hints: model.shiftHints,
                resolved: model.resolvedHints, onSelect: { _ in })
        }
        let initial = diagram().frames
        for index in urls.indices {
            model.setShiftHint(index: index, hint: .init(x: index == 1 || index == 2 ? .negativeMaximum : .positiveMaximum), asReference: false)
            let current = diagram()
            XCTAssertEqual(current.frames[index].center.x, try XCTUnwrap(model.resolvedHints[index]?.x))
            XCTAssertEqual(current.frames[index].center.y, initial[index].center.y)
            XCTAssertTrue(current.readingText(index).contains("Y ?"))
            XCTAssertTrue(current.readingText(index).contains(L10n.tr(index == 1 || index == 2 ? "panorama.shift.leftMax" : "panorama.shift.rightMax")))
        }
        XCTAssertEqual(diagram().frames.map { $0.center.x }, [18, -18, -18, 18])
        XCTAssertFalse(model.canStitch)
        let rects = diagram().frames.map { CGRect(x: $0.center.x * 4, y: 0, width: 140, height: 100) }
        let centers = CapturePositionDiagram.badgeCenters(rects)
        for i in rects.indices {
            XCTAssertTrue(rects[i].contains(centers[i]))
            for j in 0..<i { XCTAssertGreaterThanOrEqual(hypot(centers[i].x-centers[j].x, centers[i].y-centers[j].y), 18) }
        }
        model.setShiftHint(index: 0, hint: .init(y: .millimeters(-4)), asReference: false)
        XCTAssertEqual(diagram().frames[0].center.x, initial[0].center.x)
        XCTAssertEqual(diagram().frames[0].center.y, -4)
        model.clearPosition(0)
        XCTAssertEqual(diagram().frames[0].center, initial[0].center)
        XCTAssertEqual(model.plan?.origins, plan.origins)
    }

    func testDraggingAnOverlappingBadgeKeepsTheUnmovedAxisAndClampsInMillimetres() throws {
        let model = PanoramaWindowModel(urls: [])
        model.setShiftHint(index: 1, hint: .init(x: .negativeMaximum), asReference: false)
        let size = SensorSize(width: 36, height: 24, source: "test")
        let start = CGPoint(x: -18, y: 0)
        let frames = ["one", "two"].map { CapturePositionDiagram.Frame(name: $0, center: start, sensor: size) }
        let photos = Array(repeating: CGRect(x: 10, y: 10, width: 144, height: 96), count: 2)
        let badges = CapturePositionDiagram.badgeCenters(photos)
        let diagram = CapturePositionDiagram(frames: frames, cameraBody: .alpa12Max, orientation: .degrees0,
            absolute: false, numbered: true, onMove: model.moveFrame, onSelect: { _ in })
        let drag = try XCTUnwrap(diagram.draggedFrame(at: badges[1], translation: CGSize(width: 0.9, height: -24),
                                                      photos: photos, badges: badges))
        XCTAssertEqual(drag.index, 1)
        XCTAssertEqual(drag.delta, CGSize(width: 0, height: -24))
        model.moveFrame(drag.index, from: drag.start, to: drag.end)
        XCTAssertEqual(model.shiftHints[1], .init(x: .negativeMaximum, y: .millimeters(6)))
        XCTAssertNil(model.shiftHints[0])
        let clamped = try XCTUnwrap(diagram.draggedFrame(at: badges[0], translation: CGSize(width: 999, height: 1),
                                                         photos: photos, badges: badges))
        model.moveFrame(clamped.index, from: clamped.start, to: clamped.end)
        XCTAssertEqual(model.shiftHints[0], .init(x: .millimeters(18)))
        XCTAssertTrue(model.alignmentNeedsUpdate)
        XCTAssertNil(diagram.draggedFrame(at: CGPoint(x: -10, y: -10), translation: .zero, photos: photos, badges: badges))
        let outside = CGPoint(x: -50, y: -10)
        let external = CapturePositionDiagram(frames: [.init(name: "draft", center: outside, sensor: size)], cameraBody: .alpa12Max,
            orientation: .degrees0, absolute: false, onMove: model.moveFrame, onSelect: { _ in })
        let vertical = try XCTUnwrap(external.draggedFrame(at: badges[0], translation: CGSize(width: 0, height: -8),
                                                          photos: [photos[0]], badges: []))
        XCTAssertEqual(vertical.end, CGPoint(x: -50, y: -8))
    }

    func testMacPerspectiveRegistrationAndExportPreserveModeWithoutShiftMetadata() async throws {
        _ = NSApplication.shared
        let folder=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:folder)}
        let model=PanoramaWindowModel(urls:try fixtures(folder))
        model.shiftHints = [0: .init(x: .millimeters(0), y: .millimeters(0)), 1: .init(x: .millimeters(150), y: .millimeters(150))]
        model.positionReference = .init(sourceIndex:0,positionMM:CGPoint(x:4,y:5))
        model.sensorChoice = .custom;model.sensorWidth=54;model.sensorHeight=40
        model.prepare(mode:.perspective)
        XCTAssertFalse(model.canStitch)
        try await waitUntilIdle(model)
        XCTAssertNil(model.error)
        let plan=try XCTUnwrap(model.plan)
        XCTAssertEqual(plan.registrationMode,.perspective)
        let warps=try XCTUnwrap(plan.warps)
        XCTAssertEqual(warps.count,2)
        XCTAssertGreaterThan(abs(warps[1].values[1])+abs(warps[1].values[3]),0.001)
        XCTAssertTrue(model.canStitch)
        let manifest=model.exportManifest(for:plan)
        try manifest.validate()
        XCTAssertEqual(manifest.registrationMode,.perspective)
        XCTAssertNil(manifest.cameraBody);XCTAssertNil(manifest.profileID);XCTAssertNil(manifest.profileOffsetMM)
        XCTAssertTrue(manifest.frames.allSatisfy {$0.shiftMM==nil})
        let frozen=try JSONDecoder().decode(PanoramaSnapshot.self,from:JSONEncoder().encode(PanoramaSnapshot(plan:plan))).plan()
        XCTAssertEqual(frozen.registrationMode,.perspective)
        let output=folder.appendingPathComponent("perspective.dng"),engine=PanoramaEngine()
        try LinearDNGWriter.write(image:engine.renderComposite(frozen,outputLongEdge:800),context:CIContext(),to:output,manifest:manifest.encoded())
        XCTAssertEqual(try PanoramaManifest.read(from:output)?.registrationMode,.perspective)
        model.lccEnabled=true
        XCTAssertFalse(model.canStitch)
        model.changeLCC()
        XCTAssertFalse(model.lccEnabled)
        model.chooseMode()
        XCTAssertTrue(model.choosingMode);XCTAssertNil(model.plan);XCTAssertFalse(model.canStitch)
    }
    func testSeamRefreshWaitsForCurrentGeometry() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = PanoramaWindowModel(urls: try fixtures(folder))
        model.prepare(mode: .perspective)
        try await waitUntilIdle(model)
        let original = try XCTUnwrap(model.plan)
        XCTAssertTrue(model.canStitch)
        model.alignmentNeedsUpdate = true
        model.options.avoidMotion.toggle()
        model.refresh()
        XCTAssertFalse(model.busy)
        XCTAssertEqual(model.plan?.options, original.options)
        XCTAssertFalse(model.canStitch)

        model.alignmentNeedsUpdate = false
        XCTAssertFalse(model.canStitch)
        model.refresh()
        try await waitUntilIdle(model)
        XCTAssertNil(model.error)
        XCTAssertEqual(model.plan?.options, model.options)
        XCTAssertEqual(model.plan?.origins, original.origins)
        XCTAssertTrue(model.canStitch)
    }

    func testPerspectiveFailureHasNoShiftDraftAndShiftCanStillCreateDraft() async throws {
        _ = NSApplication.shared
        let folder=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:folder)}
        let urls=try fixtures(folder,textured:false),model=PanoramaWindowModel(urls:urls)
        model.plan=try PanoramaEngine().alignmentDraft(urls:urls,knownPositions:[:],sensorOverride:nil,message:"previous plan")
        model.prepare(mode:.perspective)
        XCTAssertNil(model.plan)
        try await waitUntilIdle(model)
        XCTAssertNotNil(model.error);XCTAssertNil(model.plan);XCTAssertFalse(model.canStitch)
        model.prepare(mode:.shift)
        try await waitUntilIdle(model)
        XCTAssertNil(model.error)
        let draft=try XCTUnwrap(model.plan)
        XCTAssertEqual(draft.registrationMode,.shift);XCTAssertFalse(draft.isRegistered)
        XCTAssertFalse(model.canStitch)
    }
}
