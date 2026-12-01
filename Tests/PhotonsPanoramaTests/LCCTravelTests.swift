import XCTest
@testable import PhotonsPanorama

final class LCCTravelTests: XCTestCase {
    func testStrictBoundsForRotatedAndFixedAxes() throws {
        let maxBody = try LCCTravelConstraint(centers:[.zero],body:.alpa12Max,orientation:.degrees0,calibration:.cfv100cMax2026)
        XCTAssertEqual(maxBody.constrained(CGPoint(x:200,y:19.1)),CGPoint(x:18,y:18))
        let rotated = try LCCTravelConstraint(centers:[.zero],body:.alpa12Max,orientation:.degrees90,calibration:.cfv100cMax2026)
        XCTAssertEqual(rotated.constrained(CGPoint(x:200,y:200)),CGPoint(x:24.81,y:18))
        let centers=[CGPoint(x:-0.1,y:-17),CGPoint(x:0.1,y:16)]
        let stc = try LCCTravelConstraint(centers:centers,body:.alpa12STC,orientation:.degrees90,calibration:.cfv100cMax2026)
        XCTAssertEqual(stc.bounds.width,0)
        XCTAssertEqual(stc.centerAdjustments.map(\.x),[0.1,-0.1])
        XCTAssertThrowsError(try LCCTravelConstraint(centers:[.zero,CGPoint(x:40,y:0)],body:.alpa12Max,orientation:.degrees0,calibration:nil))
    }

    func testBoston604To607AutomaticShiftAndCoverage() throws {
        guard let folder=ProcessInfo.processInfo.environment["PHOTONS_BOSTON_DIR"] else {throw XCTSkip("External Boston 3FRs")}
        let urls=(604...607).map {URL(fileURLWithPath:folder).appendingPathComponent(String(format:"B%07d.3FR",$0))}
        let temp=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:temp)}
        let store=LCCProfileStore(directory:temp)
        try store.installBundledProfile()
        let profile=try store.load(LCCLensProfile.builtInID),engine=PanoramaEngine()
        let plan=try engine.prepareLCCImages(engine.analyze(urls:urls))
        let sensor=try XCTUnwrap(plan.sources.first?.sensor),fields=try LCCCorrectionEngine.fields(profile)
        let solve=try LCCPositionSolver.solve(plan:plan,fields:fields,sensor:sensor,cameraBody:.alpa12Max,allowPairedFlats:false)
        let corrected=try engine.applyingLCC(plan,profile:profile,fields:fields,offsetMM:solve.offsetMM,sensor:sensor,crop:false,cameraBody:.alpa12Max)
        let state=try XCTUnwrap(corrected.lccState), manifest=PanoramaManifest(plan:corrected)
        let positions=try manifest.frames.indices.map {try XCTUnwrap(manifest.position(of:$0,offset:manifest.profileOffsetMM))}
        print("604–607 result",positions,"coverage",state.coveredFraction,"complete",state.complete,"size",corrected.outputSize)
        for p in positions {XCTAssertTrue(PanoramaCameraBody.alpa12Max.defaultTravel.contains(p,tolerance:1e-9),"\(p)")}
        let restored = try PanoramaSnapshot(plan:corrected).plan()
        let restoredManifest = try JSONDecoder().decode(PanoramaManifest.self,from:PanoramaManifest(plan:restored).encoded())
        XCTAssertEqual(restoredManifest.frames.map(\.shiftMM),manifest.frames.map(\.shiftMM))
        for (actual,expected) in zip(positions,manifest.frames) {
            XCTAssertEqual(actual.x,try XCTUnwrap(expected.shiftMM).x,accuracy:1e-10)
            XCTAssertEqual(actual.y,try XCTUnwrap(expected.shiftMM).y,accuracy:1e-10)
        }
        XCTAssertTrue(state.complete)
        XCTAssertEqual(corrected.origins,plan.origins)
        XCTAssertEqual(corrected.outputSize,plan.size)
    }
    func testSame607ReferenceChangesWithSelectedBody() throws {
        guard let folder=ProcessInfo.processInfo.environment["PHOTONS_BOSTON_DIR"] else {throw XCTSkip("External Boston 3FR")}
        let source=try PanoramaSource(url:URL(fileURLWithPath:folder).appendingPathComponent("B0000607.3FR"))
        let url=URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("Sources/PhotonsPanorama/Profiles/43xl-iiic-cfv100c.photonslcc")
        let profile=try LCCProfileCodec.decode(Data(contentsOf:url))
        let temp=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:temp)}
        let bodies=CameraBodyStore(directory:temp)
        try bodies.save(.custom(CameraBodyProfile(name:"Travel fixture",travel:.init(left:12,right:16,up:7,down:11))))
        let custom=try XCTUnwrap(bodies.catalog().custom.first)
        let examples:[(PanoramaCameraBody,Double)]=[(.alpa12Max,-18),(.alpa12XY,-23),(custom,-11)]
        for (body,expected) in examples {
            let result=try LCCCorrectionEngine.single(scene:source,profile:profile,position:CGPoint(x:0,y:-23),refine:false,body:body)
            XCTAssertEqual(result.position,CGPoint(x:0,y:expected))
            XCTAssertEqual(result.plan.lccState?.cameraBody,body)
            XCTAssertEqual(PanoramaManifest(plan:result.plan).frames.first?.shiftMM,result.position)
            print("0607 reference −23 mm",body.name,result.position.y)
        }
    }

    func testSingleSourceRecordedAndRefinedOutsideSeedStayInsideTheStops() throws {
        guard let folder=ProcessInfo.processInfo.environment["PHOTONS_BOSTON_DIR"] else {throw XCTSkip("External Boston 3FR")}
        let source=try PanoramaSource(url:URL(fileURLWithPath:folder).appendingPathComponent("B0000607.3FR"))
        let temp=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:temp)}
        let store=LCCProfileStore(directory:temp)
        try store.installBundledProfile()
        let profile=try store.load(LCCLensProfile.builtInID)
        for refine in [false,true] {
            let corrected=try LCCCorrectionEngine.single(scene:source,profile:profile,position:CGPoint(x:21,y:-27),refine:refine)
            XCTAssertTrue(PanoramaCameraBody.alpa12Max.defaultTravel.contains(corrected.position))
            if !refine {XCTAssertEqual(corrected.position,CGPoint(x:18,y:-18))}
            let state=try XCTUnwrap(corrected.plan.lccState)
            XCTAssertEqual(state.offsetMM,CGPoint(x:-corrected.position.x,y:-corrected.position.y))
            XCTAssertNil(state.weightedOffsets)
            XCTAssertTrue(state.complete)
        }
    }

    func testSinglePhotoSceneCandidatesRespectAPartialCaptureReading() throws {
        guard let path = ProcessInfo.processInfo.environment["PHOTONS_STANDALONE_LCC_RAW"] else {
            throw XCTSkip("Set PHOTONS_STANDALONE_LCC_RAW to a compatible 43XL + IIIc RAW")
        }
        let original = URL(fileURLWithPath:path)
        let sceneURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(original.pathExtension)
        try FileManager.default.createSymbolicLink(at:sceneURL, withDestinationURL:original)
        defer { try? FileManager.default.removeItem(at:sceneURL) }
        let scene = try PanoramaSource(url:sceneURL)
        let file = URL(fileURLWithPath:"Sources/PhotonsPanorama/Profiles/43xl-iiic-cfv100c.photonslcc")
        let profile = try LCCProfileCodec.decode(Data(contentsOf:file))
        let result = try LCCCorrectionEngine.single(scene:scene, profile:profile, refine:false,
            reading:PanoramaShiftPosition(x:7), body:.alpa12Max)
        let state = try XCTUnwrap(result.plan.lccState)
        XCTAssertTrue((5.5...8.5).contains(result.position.x))
        for member in state.weightedOffsets ?? [] {
            XCTAssertTrue((5.5...8.5).contains(-member.offsetMM.x))
        }
        try LCCCorrectionEngine.validatePreview(result.plan)
    }
}
