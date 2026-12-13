import PhotonsLocalization
import Foundation
import CoreImage

/// Both standalone correction modes share the panorama's RAW calibration pipeline.
public enum LCCCorrectionEngine {
    public static func traditional(scene:PanoramaSource,flatURL:URL,cancellation:PanoramaCancellation = .init(),
                                   progress:PanoramaEngine.Progress = {_ in}) throws->PanoramaPlan {
        let flat=try PanoramaSource(url:flatURL)
        if let issue=LCCInspector.incompatibility(scene:scene,flat:flat) {throw PanoramaFailure(issue)}
        guard let sensor=scene.sensor else {throw PanoramaFailure(L10n.tr("a56bfaee063f"))}
        var frame=try LCCCreationFrame(url:flatURL);frame.shiftX=0;frame.shiftY=0;frame.shiftConfirmed=true
        let profile=try LCCProfileBuilder.create(name:"LCC · "+flatURL.lastPathComponent,aperture:nil,notes:"Strict one-to-one flat-field correction",frames:[frame],
            sensorLongEdge:max(sensor.width,sensor.height),sensorShortEdge:min(sensor.width,sensor.height),cancellation:cancellation,progress:progress)
        let engine = PanoramaEngine()
        let plan = try engine.prepareLCCImages(engine.singlePhoto(scene, cancellation: cancellation),
            selectedFlats: [scene.url.standardizedFileURL: flatURL], cancellation: cancellation, progress: progress)
        return try engine.applyingLCC(plan, profile: profile, fields: fields(profile, cancellation: cancellation),
            offsetMM: .zero, sensor: sensor, crop: false, cancellation: cancellation, rebuildSeams: false,
            protectHighlights: false, cameraBody: .alpa12Max)
    }
    public static func fields(_ profile:LCCLensProfile,cancellation:PanoramaCancellation = .init()) throws->[LCCCaptureOrientation:LCCCorrectionField] {
        var fields:[LCCCaptureOrientation:LCCCorrectionField]=[:]
        for orientation in profile.orientations {fields[orientation]=try LCCCorrectionField(profile:profile,orientation:orientation,cancellation:cancellation)}
        return fields
    }
    public static func validatePreview(_ plan: PanoramaPlan) throws {
        guard let state = plan.lccState, state.coveredFraction > 0 else {
            throw PanoramaFailure(L10n.tr("lcc.preview.noCoverage"))
        }
        guard plan.preview != nil else { throw PanoramaFailure(L10n.tr("ipad.9d1d128ebb9f")) }
    }

    public static func single(scene:PanoramaSource,profile:LCCLensProfile,position:CGPoint? = nil,refine:Bool,physicalPosition:Bool = false, reading:PanoramaShiftPosition? = nil,
                              body:PanoramaCameraBody = .alpa12Max,orientation:PanoramaBodyOrientation = .degrees0,
                              cancellation:PanoramaCancellation = .init(),progress:PanoramaEngine.Progress = {_ in}) throws->(plan:PanoramaPlan,position:CGPoint) {
        guard let sensor=scene.sensor else {throw PanoramaFailure(L10n.tr("2b2e356aa95e"))}
        guard position.map({$0.x.isFinite && $0.y.isFinite}) ?? true else {throw PanoramaFailure(L10n.tr("9d273dbe67b9"))}
        let engine=PanoramaEngine(),fields=try fields(profile,cancellation:cancellation)
        let plan=try engine.prepareLCCImages(engine.singlePhoto(scene,cancellation:cancellation),cancellation:cancellation,progress:progress)
        var offset = position.map { reading in
            let p = physicalPosition ? reading : (profile.endStopCalibration?.position(forReading: reading, body: body, orientation: orientation) ?? reading)
            return CGPoint(x: -p.x, y: -p.y)
        } ?? .zero
        var mixture: [LCCWeightedOffset]?
        if position == nil || refine {
            let reference = Result { try LCCPositionSolver.solve(plan:plan,fields:fields,sensor:sensor,cameraBody:body,bodyOrientation:orientation,
                shiftHints:reading.map { [0:$0] } ?? [:], approximateOffset:position == nil ? nil:offset,searchRadius:3,cancellation:cancellation,progress:progress) }
            try cancellation.check()
            let legacy = try? reference.get()
            // Preserve the explicit alignment and paired-flat paths, including errors
            // reading a paired file. A failed unpaired search may still have a spatial solution.
            let hasPair = legacy.map { $0.flatCount > 0 } ?? LCCPairingStore().records().contains {
                $0.scene.standardizedFileURL == scene.url.standardizedFileURL
            }
            if position == nil, reading?.point == nil, !hasPair,
               let spatial = try sceneCorrection(plan:plan, scene:scene, profile:profile, fields:fields,
                    sensor:sensor, body:body, orientation:orientation, reading:reading, legacyOffset:legacy?.offsetMM,
                    engine:engine, cancellation:cancellation) {
                offset = spatial.offsetMM
                if spatial.candidates.count > 1 {
                    mixture = spatial.candidates.map { LCCWeightedOffset(offsetMM:$0.offsetMM, weight:$0.weight * spatial.strength) }
                }
            } else {
                offset = try reference.get().offsetMM
            }
        }
        let corrected=try engine.applyingLCC(plan,profile:profile,fields:fields,offsetMM:offset,sensor:sensor,crop:false,
            cancellation:cancellation,rebuildSeams:false,protectHighlights:false,
            cameraBody:body,bodyOrientation:orientation,weightedOffsets:mixture)
        let applied = corrected.lccState?.offsetMM ?? offset
        return (corrected,CGPoint(x:-applied.x,y:-applied.y))
    }

    private static func sceneCorrection(plan: PanoramaPlan, scene: PanoramaSource, profile: LCCLensProfile,
                                        fields: [LCCCaptureOrientation:LCCCorrectionField], sensor: SensorSize,
                                        body: PanoramaCameraBody, orientation: PanoramaBodyOrientation,
                                        reading: PanoramaShiftPosition?, legacyOffset: CGPoint?, engine: PanoramaEngine,
                                        cancellation: PanoramaCancellation) throws -> LCCSinglePhotoScorer.Result? {
        guard let linear = plan.lccLinearPreviewImages?.first,
              let placement = LCCProfileSummary(profile).placement(camera:scene.camera, exifOrientation:scene.orientation,
                    sensor:sensor, cameraBody:body, bodyOrientation:orientation, confirmation:profile.backConfirmation),
              let measured = fields[placement.variant.orientation] else { return nil }
        let field = LCCOrientedField(field:measured, bodyOrientation:placement.bodyOrientation)
        let travel = try LCCTravelConstraint(centers:[.zero], body:body, orientation:orientation,
                                             calibration:profile.endStopCalibration)
        // In a single-frame plan the frame center is the origin. The optical
        // origin has the opposite sign to a right/up reading on the back.
        let x = LCCPositionSolver.guidedRange(travel.horizontal, origins:reading?.x.map { [-$0] } ?? [])
        let y = LCCPositionSolver.guidedRange(travel.vertical, origins:reading?.y.map { [-$0] } ?? [])
        let raster = PanoramaRaster(image:linear, context:engine.context, width:48, height:36)
        return try LCCSinglePhotoScorer.solve(raster:raster, sensor:sensor, field:field, xRange:x, yRange:y,
                                              legacyOffset:legacyOffset, hasReading:reading?.x != nil || reading?.y != nil,
                                              cancellation:cancellation)
    }
    /// Rendered images have lost their original camera channels. Use measured rendered-RGB
    /// fields, never misinterpret a CFA map as an RGB map. Recorded blend weights handle mixed
    /// orientations; normalized canvas/crop coordinates survive output resizing.
    public static func postProcess(scene:PanoramaSource,manifest original:PanoramaManifest,profile:LCCLensProfile,
                                   offset:CGPoint? = nil,cameraBody:PanoramaCameraBody? = nil,cancellation:PanoramaCancellation = .init(),
                                   progress:PanoramaEngine.Progress = {_ in}) throws->(plan:PanoramaPlan,manifest:PanoramaManifest) {
        try original.validate()
        guard original.registrationMode != .perspective else { throw PanoramaFailure(PanoramaRegistrationMode.perspectiveLCCNotice) }
        guard original.geometryUnrecoverable != true else {throw PanoramaFailure(L10n.tr("fc7ac1c0b0ab"))}
        guard !original.correctionApplied else {throw PanoramaFailure(L10n.tr("edbde7a1e03c"))}
        var rendered=profile
        rendered.captures=try profile.captures.map { capture in
            var c=capture
            guard let grid=c.renderGrid else {throw PanoramaFailure(L10n.tr("630c0e121a40"))}
            c.grid=grid;return c
        }
        let fields=try fields(rendered,cancellation:cancellation),engine=PanoramaEngine()
        var plan=try engine.singlePhoto(scene,cancellation:cancellation)
        let w=512,h=max(2,Int(512*scene.size.height/scene.size.width))
        guard h<=2048 else {throw PanoramaFailure(L10n.tr("759292c5a6ab"))}
        let candidate=try offset ?? resolvePostProcessPosition(scene:scene,manifest:original,profile:profile,
            cameraBody:cameraBody,cancellation:cancellation,progress:progress).offsetMM
        let body=cameraBody ?? original.cameraBody ?? .alpa12Max
        let manifest=try postProcessManifest(original,profile:profile,offset:candidate,cameraBody:body)
        let chosenOffset=manifest.profileOffsetMM!
        let calibrations=try manifest.frames.map {frame -> LCCOrientedField in
            try postProcessField(frame:frame,profile:rendered,fields:fields,body:body,orientation:manifest.bodyOrientation)
                .scaled(by: manifest.profileScale ?? 1)
        }
        var values=[Float](repeating:1,count:w*h*4),uncovered=0,contributingPixels=0
        for y in 0..<h {
            try cancellation.check();if y%32==0 {progress(L10n.tr("f8cd32a1d0e0" , String(describing: (y)), String(describing: (h))))}
            for x in 0..<w {
                let point=manifest.canvasPoint(u:(Double(x)+0.5)/Double(w),v:(Double(y)+0.5)/Double(h))
                guard point.x.isFinite,point.y.isFinite,(0...1).contains(point.x),(0...1).contains(point.y) else {continue}
                let mx=min(manifest.maskWidth-1,max(0,Int(point.x*Double(manifest.maskWidth))))
                let my=min(manifest.maskHeight-1,max(0,Int(point.y*Double(manifest.maskHeight))))
                var response=SIMD3<Double>.zero,total=0.0,sourceWeight=0.0,missing=false
                for (i,frame) in manifest.frames.enumerated() {
                    let weight=Double(manifest.weights[i][my*manifest.maskWidth+mx])/255
                    guard weight>0.001 else {continue}
                    sourceWeight += weight
                    guard let sensor=frame.footprint else {throw PanoramaFailure(L10n.tr("e184fba3ced0"))}
                    let rect=frame.sensorRect ?? frame.rect
                    let local=frame.imageToCanvas?.inverse?.point(point) ?? CGPoint(x:(point.x-rect.minX)/rect.width,y:(point.y-rect.minY)/rect.height)
                    let unwarped=CGPoint(x:rect.minX+local.x*rect.width,y:rect.minY+local.y*rect.height)
                    let delta=frame.centerAdjustmentMM ?? .zero
                    let physical=CGPoint(x:(unwarped.x-0.5)*sensor.width/rect.width+delta.x-chosenOffset.x,
                                     y:(0.5-unwarped.y)*sensor.height/rect.height+delta.y-chosenOffset.y)
                    if let g=calibrations[i].gain(at:physical) {
                        let exposureWeight=weight*(manifest.exposureGains?[i] ?? 1)
                        let photometry=manifest.photometricFields?[i].gain(at:local) ?? SIMD3(repeating:1)
                        // A blended pixel contains weighted *responses*, not weighted correction
                        // gains: C = S Σ(w e p / g). Remove shading and baked-in RGB photometry
                        // while retaining the recorded exposure: C' = S Σ(w e).
                        response += photometry/g*exposureWeight;total += exposureWeight
                    }
                    else {missing=true}
                }
                // Warped panoramas have empty canvas corners. Those pixels do not need a lens
                // calibration, and must not count as missing measured profile coverage.
                guard sourceWeight>0.001 else {continue}
                contributingPixels += 1
                if total>0 && !missing {
                    let gain=SIMD3(repeating:total)/response,o=(y*w+x)*4
                    values[o]=Float(gain.x);values[o+1]=Float(gain.y);values[o+2]=Float(gain.z)
                } else {uncovered += 1}
            }
        }
        guard contributingPixels>0,Double(uncovered)<Double(contributingPixels)*0.01 else {throw PanoramaFailure(L10n.tr("511abfcff05c"))}
        let image=CIImage(bitmapData:values.withUnsafeBytes {Data($0)},bytesPerRow:w*16,size:CGSize(width:w,height:h),format:.RGBAf,colorSpace:PanoramaEngine.linearSpace)
            .transformed(by:CGAffineTransform(scaleX:scene.size.width/Double(w),y:scene.size.height/Double(h)))
        let sensor=manifest.frames.first!.sensor!
        plan.lccState=PanoramaLCCState(profileID:profile.id,profileName:profile.name,profileScale:manifest.profileScale,offsetMM:chosenOffset,
            gainImages:[image],usesFixedDecode:[true],complete:uncovered==0,coveredFraction:1-Double(uncovered)/Double(contributingPixels),
            suggestedCropRect:nil,cropRect:nil,footprintRects:[],sensor:sensor,
            exposureEV:0,protectHighlights:false,cameraBody:body,bodyOrientation:manifest.bodyOrientation)
        plan.previewImages=[engine.applyGain(plan.previewImages[0],gain:image,scale:plan.previewScale)]
        engine.renderPreview(&plan)
        return (plan,manifest)
    }

    public static func postProcessManifest(_ original: PanoramaManifest, profile: LCCLensProfile,
                                           offset: CGPoint, cameraBody: PanoramaCameraBody) throws -> PanoramaManifest {
        guard offset.x.isFinite,offset.y.isFinite else {throw PanoramaFailure(L10n.tr("9d273dbe67b9"))}
        var (manifest,travel)=try postPlacement(original,profile:profile,body:cameraBody)
        let applied=travel.constrained(offset)
        let footprints = try postFootprints(manifest, profile: profile, body: cameraBody)
        let scale = LCCProfileFootprint.scale(for: footprints, offset: applied)
        manifest.profileScale = scale > 1 ? scale : nil
        manifest.profileID=profile.id;manifest.profileName=profile.name
        manifest.profileOffsetMM=applied;manifest.correctionApplied=true;manifest.correctionMethod="rendered-rgb-post-correction"
        for i in manifest.frames.indices {
            let shift=manifest.position(of:i,offset:applied)
            manifest.frames[i].shiftMM=shift
        }
        return manifest
    }
}
