#if os(iOS)
import SwiftUI
import PhotonsLocalization
import UniformTypeIdentifiers
import PhotonsCore
import PhotonsExport
import PhotonsPanorama
import PhotonsWorkspaceUI

struct MobileCameraBodyPicker: View {
    @Binding var selection: PanoramaCameraBody
    @State private var bodies=PanoramaCameraBody.allCases

    var body: some View {
        Picker(L10n.tr("ee38b80c37d9"),selection:$selection) {
            ForEach(bodies) { Text($0.name).tag($0) }
            if !bodies.contains(selection) { Text(selection.name).tag(selection) }
        }
        .accessibilityIdentifier("cameraBody.picker")
        .onAppear { bodies=CameraBodyStore().catalog().bodies }
    }
}

struct MobileLCCSheet: View {
    @Environment(\.locale) private var interfaceLocale
    @ObservedObject var model: MobileWorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @State private var sourceInfo: PanoramaSource?
    @State private var embedded: PanoramaManifest?
    @State private var showGeometryWarning=false
    private var missingGeometry: Bool { sourceInfo.map {sensorFormat.needsGeometry(source:$0,embedded:embedded)} ?? false }
    @State private var traditional = false
    @State private var sensorFormat = LCCSensorFormat()
    @State private var flat: URL?
    @State private var flatPicker = false
    @StateObject private var backReview = LCCBackReview()
    @State private var profileID: UUID?
    @State private var libraryReading: PanoramaShiftPosition?
    @State private var manual = false
    @State private var position = CGPoint.zero
    @State private var refine = false
    @State private var reference = -1
    @State private var bodyType = PanoramaCameraBody.alpa12Max
    @State private var orientation = PanoramaBodyOrientation.degrees0
    @State private var cropToLCC = false
    private struct GeometryKey: Equatable { let photo:String?; let format:LCCSensorFormat; let body:PanoramaCameraBody; let orientation:PanoramaBodyOrientation }
    private struct Input: Equatable {
        let photo: String?
        let profile: UUID?
        let format: LCCSensorFormat
        let body: PanoramaCameraBody
        let orientation: PanoramaBodyOrientation
        let position: CGPoint?
        let refine: Bool
        let traditional: Bool
    }
    private var input: Input {
        Input(photo:model.active?.id, profile:profileID, format:sensorFormat, body:bodyType,
              orientation:orientation, position:manual ? position : nil, refine:manual && refine, traditional:traditional)
    }
    @State private var original: MobileFrame?
    @State private var geometry: PanoramaManifest?
    @State private var dragOrigin: CGPoint?
    @State private var reviewedInput: Input?
    @State private var pendingPreview: Task<Void,Never>?
    @State private var reviewed: (plan: PanoramaPlan, manifest: PanoramaManifest?, frame: MobileFrame)?
    private var hasBlendedPosition: Bool {
        reviewedInput == input && reviewed?.plan.lccState?.weightedOffsets != nil
    }
    @State private var showingOriginal = false
    @State private var operation: PanoramaCancellation?
    @State private var failure: String?
    @State private var writeback: CapturePositionWriteback?
    private func acceptReview() {
        guard let reviewed,reviewedInput == input else {return}
        model.acceptLCCPreview(reviewed.plan,manifest:reviewed.manifest,frame:reviewed.frame)
        dismiss()
    }
    private var panorama: PanoramaPlan? { model.plan.flatMap { $0.sources.count > 1 ? $0 : nil } }
    var body: some View {
        let _ = interfaceLocale // Rebuild plain translated strings on live language changes.
        Form {
            if panorama == nil, !traditional, let image = (showingOriginal ? original?.image : reviewed?.frame.image) ?? original?.image {
                Section {
                    if reviewed != nil { LCCPreviewComparison(showingOriginal:$showingOriginal) }
                    if hasBlendedPosition, let offsets = reviewed?.plan.lccState?.weightedOffsets {
                        Text(LCCWeightedOffset.explanation(for:offsets)).font(.caption).foregroundStyle(.secondary)
                    }
                    GeometryReader { viewport in
                        MobilePhotoCanvas(image:image,hdr:model.hdr,identity:(model.active?.id ?? "lcc") + (manual ? "-align" : "-review"),
                            accessibilityID:"lcc.preview.image",fullSize:reviewed?.plan.outputSize)
                            .allowsHitTesting(!manual)
                        if manual, let geometry {
                            let scale=min(viewport.size.width/CGFloat(image.width),viewport.size.height/CGFloat(image.height))
                            let size=CGSize(width:CGFloat(image.width)*scale,height:CGFloat(image.height)*scale)
                            Color.clear.frame(width:size.width,height:size.height).contentShape(Rectangle())
                                .gesture(DragGesture().onChanged { drag in
                                    guard let start=geometry.physicalPoint(u:drag.startLocation.x/size.width,v:drag.startLocation.y/size.height),
                                          let end=geometry.physicalPoint(u:drag.location.x/size.width,v:drag.location.y/size.height) else { return }
                                    let anchor=dragOrigin ?? position
                                    dragOrigin=anchor;position=CGPoint(x:anchor.x+start.x-end.x,y:anchor.y+start.y-end.y)
                                }.onEnded { _ in dragOrigin=nil })
                                .position(x:viewport.size.width/2,y:viewport.size.height/2)
                        }
                    }.frame(height:300)
                    Button(L10n.tr("c5160c4ce0c4")) {
                        guard let reviewed,reviewedInput == input else { return }
                        let manifest=reviewed.manifest ?? PanoramaManifest(plan:reviewed.plan)
                        let positions=CapturePositionWriteback.positions(plan:reviewed.plan,manifest:manifest,standalone:true)
                        guard !positions.isEmpty else { acceptReview(); return }
                        Task { @MainActor in
                            do {
                                let library=try await model.engine.capturePositions(model.active.map {[$0]} ?? [])
                                if let proposal=try CapturePositionWriteback(library:library,positions:positions) { writeback=proposal }
                                else { acceptReview() }
                            } catch {failure=error.localizedDescription}
                        }
                    }.disabled(reviewedInput != input || operation != nil).accessibilityIdentifier("lcc.preview.apply")
                        .tourTarget("profile.result").id("profile.result")
                }
            }
            Section(L10n.tr("ipad.ecfd2c203987")) {
                HStack {
                    Picker(L10n.tr("ipad.52a0f9b65b27"), selection: $traditional) {
                        Text(L10n.tr("5c30b533510f")).tag(false)
                        if panorama == nil { Text(L10n.tr("ipad.034223f5e897")).tag(true) }
                    }.pickerStyle(.segmented).accessibilityIdentifier("lcc.method")
                    ToolTutorialButton().buttonStyle(.borderless)
                }.tourTarget("lcc.method").id("lcc.method")
                if panorama == nil {
                    LCCSensorFormatPicker(format:$sensorFormat,recorded:embedded?.frames.first?.sensor ?? sourceInfo?.sensor)
                    LCCNativePanoramaPicker(format:$sensorFormat,hasGeometry:embedded?.frames.allSatisfy { $0.sensor != nil } == true,missing:missingGeometry)
                }
                if traditional {
                    Button(flat?.lastPathComponent ?? L10n.tr("ipad.0e482b24c61f")) { flatPicker = true }.tourTarget("flat.select").id("flat.select")
                    Text(L10n.tr("ipad.2a748956e4a0")).font(.caption).foregroundStyle(.secondary)
                } else {
                    Picker(L10n.tr("5c30b533510f"), selection: $profileID) {
                        Text(L10n.tr("ipad.416c3478ef2c")).tag(UUID?.none)
                        ForEach(model.profiles) { Text($0.name).tag(Optional($0.id)) }
                    }.tourTarget("profile.gear").id("profile.gear")
                    MobileCameraBodyPicker(selection:$bodyType)
                    PanoramaBodyOrientationPicker(cameraBody: bodyType, selection: $orientation)
                    if panorama != nil {
                        Toggle(L10n.tr("ipad.2c1f86e2653a"), isOn: $cropToLCC).toggleStyle(MobileCheckboxStyle()).accessibilityIdentifier("lcc-crop-coverage")
                    }
                    if let reading = libraryReading {
                        Text(L10n.tr("lcc.libraryReading",reading.x.map { String($0) } ?? "?",reading.y.map { String($0) } ?? "?")).font(.caption)
                    }
                    Toggle(L10n.tr("ipad.866dd753c78b"), isOn: Binding(get:{ manual },set:{ enabled in
                        if enabled, panorama == nil, let result=reviewed,let offset=result.plan.lccState?.offsetMM {
                            position=result.manifest?.pictureCenter(offset:offset) ?? CGPoint(x:-offset.x,y:-offset.y)
                            if hasBlendedPosition {
                                if libraryReading?.x == nil { position.x=position.x.rounded() }
                                if libraryReading?.y == nil { position.y=position.y.rounded() }
                                refine=false
                            }
                        }
                        libraryReading=nil;manual=enabled
                    })).tourTarget("profile.manual").id("profile.manual")
                    if manual {
                        if let plan = panorama {
                            Picker(L10n.tr("lcc.position.reference"), selection: $reference) {
                                Text(L10n.tr("ipad.af6d15f68a25")).tag(-1)
                                ForEach(Array(plan.sources.enumerated()), id: \.offset) { i,source in Text(source.url.lastPathComponent).tag(i) }
                            }
                        }
                        MobilePositionFields(position: $position)
                        if panorama == nil {
                            Toggle(L10n.tr("ipad.22563b53a721"), isOn:$refine)
                            Text(L10n.tr("lcc.alignment.drag")).font(.caption).foregroundStyle(.secondary)
                            Button(L10n.tr("4cc3885c182e")) { position = .zero }
                        }
                    }
                    Text(L10n.tr("ipad.3792ce8c11f1")).font(.caption).foregroundStyle(.secondary)
                }
            }
            if panorama == nil, !traditional, let geometry, let sensor=geometry.frames.first?.sensor,
               let center=geometry.pictureCenter(offset:reviewed?.plan.lccState?.offsetMM ?? geometry.profileOffsetMM ?? .zero) {
                let current = reviewedInput == input && reviewed != nil ? center :
                    (manual ? position : CGPoint(x:libraryReading?.x ?? center.x, y:libraryReading?.y ?? center.y))
                Section(L10n.tr("ipad.d381b5a2772c")) {
                    if let size=geometry.visiblePhysicalSize {
                        Text(String(format:L10n.tr("lcc.native.size"),size.width,size.height)).font(.caption)
                    }
                    MobileDraggablePositions(names:[model.active?.name ?? ""],sensor:sensor,frameSize:geometry.visiblePhysicalSize,
                        travel:bodyType.travel(at:orientation),positions:.constant([0:current]),selected:.constant(0),
                        approximatePosition:hasBlendedPosition) { _,_,end in
                            libraryReading=nil; position=end; refine=false; manual=true
                        }.frame(height:200)
                }
            }
            if let plan = panorama { Section(L10n.tr("ipad.d381b5a2772c")) { MobilePositionDiagram(plan: plan).frame(height: 260) } }
            Section {
                if let failure { Text(failure).foregroundStyle(.orange) }
                if operation != nil { ProgressView(L10n.tr("lcc.preview.calculate")) }
                Button(L10n.tr(panorama == nil && !traditional ? "lcc.preview.calculate" : "ipad.01e027a09783")) {
                    submitCorrection()
                }.disabled(operation != nil || missingGeometry || !sensorFormat.valid || (traditional ? flat == nil : profileID == nil)).accessibilityIdentifier("solve-lcc").tourTarget("lcc.solve").id("lcc.solve")
            } footer: {
                Text(L10n.tr("ipad.a304e0f5b8e8"))
            }
        }.scrollToTourSteps()
            .firstVisitTutorial(panorama == nil ? (traditional ? .lccFlat : .lccProfile) : nil)
            .navigationTitle(L10n.tr("ipad.40c527f3f714"))
            .onAppear {
                profileID=panorama?.lccState?.profileID ?? model.profiles.first?.id
                cropToLCC=panorama?.lccState?.cropRect != nil
                if let panorama {
                    bodyType=panorama.lccState?.cameraBody ?? model.manifest?.cameraBody ?? bodyType
                    orientation=panorama.lccState?.bodyOrientation ?? model.manifest?.bodyOrientation ?? orientation
                }
            }
            .task(id:model.active?.id) {
                guard panorama == nil, let photo=model.active else {return}
                do {
                    let sources=try await model.engine.sourceInfo([photo])
                    let recorded=try PanoramaManifest.read(from:photo.url)
                    try Task.checkCancellation()
                    if let source=sources.first {
                        if let recorded { bodyType=recorded.cameraBody ?? bodyType;orientation=recorded.bodyOrientation }
                        embedded=recorded; sourceInfo=source; sensorFormat.configure(for:source,embedded:recorded)
                        showGeometryWarning=missingGeometry
                    }
                    let library=try await model.engine.capturePositions([photo])
                    try Task.checkCancellation()
                    let record=try library.annotation(photo.url)
                    libraryReading=record?.shiftReading
                    if let id=record?.lensID.flatMap(UUID.init(uuidString:)),model.profiles.contains(where:{$0.id==id}) {profileID=id}
                    if let body=CameraBodyStore().catalog().bodies.first(where:{$0.id==record?.bodyID}) {bodyType=body}
                    if let p=libraryReading?.point {position=p;manual=true;refine=false}
                } catch is CancellationError {} catch {failure=error.localizedDescription}
            }
            .task(id: GeometryKey(photo:model.active?.id,format:sensorFormat,body:bodyType,orientation:orientation)) {
                guard panorama == nil, let photo=model.active,sensorFormat.valid,!missingGeometry else {return}
                let token=PanoramaCancellation(isCancelled:{Task.isCancelled})
                do {
                    let (frame,placement)=try await model.engine.originalLCCFrame(photo,format:sensorFormat,body:bodyType,orientation:orientation,hdr:model.hdr,cancellation:token)
                    try Task.checkCancellation(); original=frame; geometry=placement
                } catch is CancellationError {} catch { if !Task.isCancelled {failure=error.localizedDescription} }
            }
            .lccBackReview(backReview)
            .onChange(of:input) { previous, next in
                if previous.photo != next.photo || previous.profile != next.profile { backReview.reset() }
                pendingPreview?.cancel()
                operation?.cancel(); operation=nil; reviewedInput=nil; failure=nil
                if previous.photo != next.photo || previous.format != next.format { original=nil; geometry=nil }
                if previous.profile != next.profile || previous.format != next.format || previous.photo != next.photo ||
                    previous.orientation != next.orientation || previous.body != next.body || previous.traditional != next.traditional || !manual {
                    reviewed=nil
                }
                if panorama == nil, manual, !traditional, profileID != nil, sensorFormat.valid {
                    pendingPreview=Task { @MainActor in
                        do { try await Task.sleep(for:.milliseconds(250)) } catch { return }
                        calculatePreview()
                    }
                }
            }
            .onChange(of:missingGeometry) { _, missing in if missing {showGeometryWarning=true} }
            .alert(L10n.tr("a4f7cbe44e92"),isPresented:$showGeometryWarning) { Button(L10n.tr("slices.ok")) {} } message: { Text(L10n.tr("lcc.native.missing")) }
            .onDisappear { pendingPreview?.cancel(); operation?.cancel(); operation=nil }
            .sheet(item:$writeback) { proposal in
                CapturePositionWritebackView(proposal:proposal) { accepted in
                    writeback=nil
                    if accepted {acceptReview()}
                }
            }
            .fileImporter(isPresented: $flatPicker, allowedContentTypes: [.rawImage]) { result in
                do { flat = try result.get() } catch { model.error = error.localizedDescription }
            }
    }
    private func submitCorrection() {
        if panorama == nil && !traditional { calculatePreview(); return }
        if let plan = panorama, let profileID {
            let confirmation = model.profiles.first(where: { $0.id == profileID }).flatMap {
                LCCBackConfirmation(profile: $0, cameras: plan.sources.map(\.camera), sources: plan.sources.map(\.url))
            }
            if backReview.requiresDecision(confirmation, resume: { submitCorrection() }) { return }
            var offset: CGPoint?
            if manual {
                if reference >= 0, let sensor = plan.sources[reference].sensor {
                    let profile = model.profiles.first { $0.id == profileID }
                    let physical = profile?.resolvedEndStops?.position(forReading: position, body: bodyType, orientation: orientation) ?? position
                    offset = PanoramaPositionReference(sourceIndex: reference, positionMM: physical).profileOffset(in: plan, sensor: sensor)
                } else { offset = CGPoint(x: -position.x, y: -position.y) }
            }
            model.correctPanorama(profileID: profileID, offset: offset, body: bodyType, orientation: orientation, cropToCoverage: cropToLCC, confirmation: confirmation)
        } else {
            model.correct(flat: traditional ? flat : nil, profileID: profileID,
                position: manual ? position : nil, refine:false, sensorFormat:sensorFormat, body: bodyType, orientation: orientation)
        }
        dismiss()
    }

    private func calculatePreview() {
        guard let photo=model.active, let profileID else { return }
        operation?.cancel()
        let token=PanoramaCancellation(), settings=input, hdr=model.hdr
        operation=token; failure=nil
        Task { @MainActor in
            do {
                if original == nil {
                    let (frame,placement)=try await model.engine.originalLCCFrame(photo,format:settings.format,body:settings.body,orientation:settings.orientation,hdr:hdr,cancellation:token)
                    try token.check()
                    original=frame;geometry=placement
                }
                try token.check()
                let confirmation = model.profiles.first(where: { $0.id == profileID }).flatMap {
                    LCCBackConfirmation(profile: $0, cameras: geometry?.frames.map(\.camera) ?? [], sources: [photo.url])
                }
                if backReview.requiresDecision(confirmation, resume: { calculatePreview() }) {
                    operation = nil
                    return
                }
                let result=try await model.engine.correct(photo, flat:nil, profileID:profileID,
                    position:settings.position, refine:settings.refine, sensorFormat:settings.format, physicalPosition:libraryReading == nil,reading:manual ? nil:libraryReading,
                    body:settings.body, orientation:settings.orientation, confirmation:confirmation, cancellation:token, progress:{ _,_ in })
                try LCCCorrectionEngine.validatePreview(result.0)
                let frame=try await model.engine.frame(result.0, hdr:hdr)
                try token.check()
                reviewed=(result.0,result.1,frame); reviewedInput=settings; showingOriginal=false
            } catch {
                guard operation === token else { return }
                failure=error.localizedDescription; reviewed=nil
            }
            if operation === token { operation=nil }
        }
    }
}
struct MobilePositionFields: View {
    @Environment(\.locale) private var interfaceLocale
    @Binding var position: CGPoint
    var body: some View {
        let _ = interfaceLocale // Rebuild plain translated strings on live language changes.
        HStack {
            Text("X").foregroundStyle(.secondary)
            TextField("X", value: Binding<Double>(get: { Double(position.x) }, set: { position.x = CGFloat($0) }), format: .number.precision(.fractionLength(0...2))).keyboardType(.numbersAndPunctuation)
            Text("Y").foregroundStyle(.secondary)
            TextField("Y", value: Binding<Double>(get: { Double(position.y) }, set: { position.y = CGFloat($0) }), format: .number.precision(.fractionLength(0...2))).keyboardType(.numbersAndPunctuation)
            Text("mm").foregroundStyle(.secondary)
        }.textFieldStyle(.roundedBorder)
    }
}
struct MobileProfilesSheet: View {
    @Environment(\.locale) private var interfaceLocale
    @ObservedObject var model: MobileWorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @State private var importer = false
    @State private var creating = false
    @State private var showingCreationGuide = false
    @State private var name = L10n.tr("ipad.16e850a2bbae")
    @State private var frames: [LCCCreationFrame] = []
    @State private var sensorWidth = 43.8
    @State private var sensorHeight = 32.9
    var body: some View {
        let _ = interfaceLocale // Rebuild plain translated strings on live language changes.
        Form {
            Section(L10n.tr("ipad.441d4af6ac66")) {
                ForEach(model.profiles) { profile in
                    NavigationLink {
                        MobileProfileDetails(model: model, id: profile.id)
                    } label: {
                        VStack(alignment: .leading,spacing: 4) {
                            Text(profile.name)
                            Text(profile.camera).font(.caption).foregroundStyle(.secondary)
                            Text(L10n.tr("ipad.fea6d2b29f66", String(describing: (profile.captureCount)), String(describing: (profile.variants.count)))).font(.caption)
                        }
                    }.accessibilityIdentifier("lens-profile-\(profile.id.uuidString)")
                }
                Button(L10n.tr("ipad.456d8498f8b7")) { importer = true }.tourTarget("settings.ipad.lenses")
            }
            Section(L10n.tr("ipad.dbee444b0470")) {
                Text(L10n.tr("ipad.bf994aee8e7e")).font(.caption)
                if !creating {
                    Button(L10n.tr("ipad.499f4ce1b25d", String(describing: (model.selected.count)))) {
                        let urls = model.selectedPhotos.map(\.url)
                        Task {
                            do {
                                frames = try await Task.detached { try urls.map { try LCCCreationFrame(url: $0) } }.value
                                if let sensor = frames.first?.source.sensor { sensorWidth = sensor.width; sensorHeight = sensor.height }
                                creating = true
                                showingCreationGuide = true
                            } catch { model.error = error.localizedDescription }
                        }
                    }.disabled(model.selected.isEmpty).accessibilityIdentifier("profile-create-start")
                } else {
                    TextField(L10n.tr("ipad.d3663280e101"), text: $name)
                    DigitalBackMenu { back in
                        sensorWidth = back.width
                        sensorHeight = back.height
                    }
                    LabeledContent(L10n.tr("ipad.4196e68453f4")) { TextField(L10n.tr("ipad.3019947b6daf"), value: $sensorWidth, format: .number) }
                    LabeledContent(L10n.tr("ipad.6e9c2ba66c65")) { TextField(L10n.tr("ipad.bfe2eca40179"), value: $sensorHeight, format: .number) }
                    ForEach(frames.indices, id: \.self) { i in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(frames[i].source.url.lastPathComponent)
                            MobilePositionFields(position: Binding(get: { CGPoint(x: frames[i].shiftX, y: frames[i].shiftY) }, set: { frames[i].shiftX = $0.x; frames[i].shiftY = $0.y }))
                            Toggle(L10n.tr("ipad.77155e96c8eb"), isOn: $frames[i].shiftConfirmed)
                        }
                    }
                    Button(L10n.tr("ipad.61d30d997d13")) {
                        model.createProfile(name: name, frames: frames,
                            sensor: SensorSize(width: sensorWidth, height: sensorHeight, source: "Manual")); dismiss()
                    }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || !frames.allSatisfy(\.shiftConfirmed))
                }
            }
        }.navigationTitle(L10n.tr("ipad.bf744e98a728"))
            .sheet(isPresented: $showingCreationGuide) {
                LCCCreationTutorial { showingCreationGuide = false }
                    .presentationDetents([.large])
            }
            .fileImporter(isPresented: $importer, allowedContentTypes: [UTType(filenameExtension: "photonslcc") ?? .data]) { result in
                do { model.importProfile(try result.get()); dismiss() } catch { model.error = error.localizedDescription }
            }
    }
}
/// Common controls for a single image, panorama or fixed-size slice group.
struct MobileExportEncoding: View {
    @Binding var settings: MobileExportSettings
    let size: ImageSize?
    var panorama: CGSize?
    var slices = false

    private var formats: [String] {
        if slices { return ExportFormat.availableHere.map(\.rawValue) }
        return settings.hdr ? ["heic", "jpeg", "tiff", "png", "dng"] : ["jpeg", "heic", "tiff", "png"]
    }
    private var tiffChoices: [TIFFCompression] {
        settings.tiffChoices(sourceLongEdge: max(size?.width ?? 0, size?.height ?? 0))
    }

    var body: some View {
        Picker(L10n.tr("ipad.ceab5645f7ee"), selection: $settings.hdr) {
            Text("HDR").tag(true)
            Text("SDR").tag(false)
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier(slices ? "slices-range" : "export-range")
        .onChange(of: settings.hdr) { _, hdr in
            if !hdr && settings.format == "dng" { settings.format = "tiff" }
        }
        Picker(L10n.tr("0e8b1c78c5f3"), selection: $settings.format) {
            ForEach(formats, id: \.self) {
                Text($0 == "dng" ? L10n.tr("ipad.d593198f3a9f") : $0.uppercased()).tag($0)
            }
        }.accessibilityIdentifier("export-format").tourTarget("output.format").id("output.format")
        if settings.format == "tiff" {
            if !settings.hdr {
                Picker(L10n.tr("09220325fb3e"), selection: $settings.tiffBitDepth) {
                    ForEach([8, 16], id: \.self) { depth in
                        Text(L10n.tr("60dcc1d0f458", String(depth))).tag(depth)
                    }
                }
            }
            Picker(L10n.tr("tiff.compression"), selection: $settings.tiffCompression) {
                ForEach(tiffChoices, id: \.self) { mode in Text(mode.displayName).tag(mode) }
            }
            .onChange(of: tiffChoices, initial: true) { _, choices in
                if !choices.contains(settings.tiffCompression) { settings.tiffCompression = .zip }
            }
        }
        if !slices {
            Picker(L10n.tr("dc4ffb23c9a3"), selection: $settings.longEdge) {
                Text(L10n.tr("ipad.961306829a55")).tag(0)
                Text(L10n.tr("ipad.650d29374447")).tag(2048); Text(L10n.tr("ipad.a4cc512bd538")).tag(4096); Text(L10n.tr("ipad.f702ee55003d")).tag(6000)
            }.accessibilityIdentifier("export-size").tourTarget("output.size").id("output.size")
            if settings.longEdge == 0, let size = panorama {
                Text(L10n.tr("ipad.e637f11069bb", String(describing: (Int(size.width))), String(describing: (Int(size.height))))).font(.caption).foregroundStyle(.secondary)
            }
        }
        if ExportFormat(rawValue: settings.format)?.supportsQuality == true
            || (settings.format == "tiff" && settings.tiffCompression == .jpeg) {
            if slices {
                LabeledContent(L10n.tr("55847d2e5bed"), value: settings.quality.formatted(.percent.precision(.fractionLength(0))))
                Slider(value: $settings.quality, in: 0.1...1, step: 0.01) { Text(L10n.tr("55847d2e5bed")) }
                    .accessibilityIdentifier("slices-quality")
            } else {
                Slider(value: $settings.quality, in: 0.5...1) { Text(L10n.tr("55847d2e5bed")) }
            }
        }
    }
}

struct MobileExportSheet: View {
    @Environment(\.locale) private var interfaceLocale
    @ObservedObject var model: MobileWorkspaceModel
    var cropUncovered = false
    var onExport: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State private var settings = MobileExportSettings()
    @State private var exportError: String?
    @State private var writeback: CapturePositionWriteback?
    @StateObject private var authorization = PhotoExportAuthorization()
    private var operation: PhotoExportOperation {
        guard let plan = model.plan else { return .standard }
        return plan.sources.count > 1 ? .panorama : .lcc
    }
    private func prepareExport() {
        exportError = nil
        guard let plan=model.plan,plan.sources.count > 1 else {startExport();return}
        let positions=CapturePositionWriteback.positions(plan:plan,manifest:model.manifest ?? PanoramaManifest(plan:plan),standalone:false)
        guard !positions.isEmpty else {startExport();return}
        Task { @MainActor in
            do {
                let library=try await model.engine.capturePositions(model.selectedPhotos)
                if let proposal=try CapturePositionWriteback(library:library,positions:positions) {writeback=proposal}
                else {startExport()}
            } catch {exportError=error.localizedDescription}
        }
    }
    private func startExport() {
        var request=settings
        request.cropUncovered=cropUncovered
        model.export(request,onFailure:{exportError=$0},onSaved:{onExport();dismiss()})
    }
    @State private var sampledSize: (ExportSizeRequest, ExportFileSizeEstimate)?
    private var panoramaSize: CGSize? { model.plan?.outputSize(cropUncovered: cropUncovered) }
    private var contentSize: ImageSize? {
        if let size = panoramaSize { return ImageSize(width: Int(size.width), height: Int(size.height)) }
        if let size = model.frame?.fullSize { return size }
        guard let photo = model.active, photo.width > 0, photo.height > 0 else { return nil }
        return model.edit.geometry.outputPixels(in: ImageSize(width: photo.width, height: photo.height))
    }
    private var estimatedSizeLabel: some View {
        let request = ExportSizeRequest(contents: contentSize.map { [$0] } ?? [], preset: settings.preset,
                                        linearDNG: settings.format == "dng",
                                        preview: model.frame?.image ?? model.plan?.previewImage(cropUncovered: cropUncovered))
        let estimate = sampledSize?.0 == request ? sampledSize?.1 : ExportFileSizeEstimator.estimate(
            contents: request.contents, preset: request.preset, linearDNG: request.linearDNG)
        return Text(ExportFileSizeText.summary(estimate))
            .font(.subheadline).monospacedDigit().accessibilityIdentifier("export-size-estimate")
            .task(id: request) {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                let result = await request.measure()
                if let result, !Task.isCancelled { sampledSize = (request, result) }
            }
    }
    var body: some View {
        let _ = interfaceLocale // Rebuild plain translated strings on live language changes.
        Form {
            Section {
                MobileExportEncoding(settings: $settings, size: contentSize, panorama: panoramaSize)
            } footer: { Text(L10n.tr("ipad.112c02e83fc1")) }
            .disabled(model.busy)
            Section {
                Text(L10n.tr("ipad.d153ac56fa98", Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Photons"))
                if !model.busy { estimatedSizeLabel; ToolTutorialButton() }
                if let exportError {
                    Text(exportError).foregroundStyle(.orange).accessibilityIdentifier("export-error")
                }
                if model.busy {
                    ProgressView(value: model.progress) { Text(model.status) }
                    Button(L10n.tr("ipad.a1d26b85bf20")) { model.cancel() }
                } else {
                    Button(L10n.tr("ipad.bf930788929a") + (operation.requirement == .omni ? PhotonsBilling.omniSuffix : "")) {
                        authorization.request(operation, proceed: prepareExport)
                    }.accessibilityIdentifier("confirm-export").tourTarget("output.save").id("output.save")
                }
            }
        }.scrollToTourSteps().disabled(authorization.busy)
        .exportSubscriptions(authorization)
        .sheet(item:$writeback) { proposal in
            CapturePositionWritebackView(proposal:proposal) { accepted in
                writeback=nil
                if accepted { startExport() }
            }
        }.interactiveDismissDisabled(model.busy).navigationTitle(L10n.tr("76420433f22d")).onAppear { settings.hdr = model.hdr }
    }
}
struct MobileSettingsView: View {
    @Environment(\.locale) private var interfaceLocale
    var libraryOnly = false
    @ObservedObject var model: MobileWorkspaceModel
    var onShowGuide: (() -> Void)? = nil
    @AppStorage("photons.mobile.skipDuplicates") private var skipDuplicates = true
    @AppStorage("photons.historyDepth") private var historyDepth = 20
    @State private var decoderPreference = DecoderVersionPreference.setting
    @AppStorage("photons.language") private var language = "system"
    var body: some View {
        let _ = interfaceLocale // Rebuild plain translated strings on live language changes.
        Form {
            if !libraryOnly { Section(L10n.tr("cameraBodies.generalTab")) {
                Picker(L10n.tr("9f6fee1aba17"),selection: $language) { Text(L10n.tr("ipad.language.system")).tag("system"); Text("English").tag("en"); Text("简体中文").tag("zh-Hans") }
                    .accessibilityIdentifier("interface-language").tourTarget("settings.ipad.general")
                Text(L10n.tr("ipad.c13332b27e49")).font(.caption).foregroundStyle(.secondary)
            } }
            if let onShowGuide {
                Section(L10n.tr("workspaceHelp.title")) {
                    Button(L10n.tr("workspaceHelp.replay"), action: onShowGuide)
                        .accessibilityIdentifier("settings.help.replay")
                }
            }
            if libraryOnly { Section(L10n.tr("ipad.dc20b3d5d2cd")) {
                LabeledContent(L10n.tr("ipad.dc20b3d5d2cd"), value: L10n.tr("ipad.a55b98326758"))
                LabeledContent(L10n.tr("ipad.6313ce0c3805"), value: "\(model.photos.count)").tourTarget("settings.ipad.library")
                Toggle(L10n.tr("ipad.d93000bd52a0"), isOn: $skipDuplicates)
                Text(L10n.tr("ipad.0c69ad7b242b")).font(.caption).foregroundStyle(.secondary)
            }
            } else {
            Section(L10n.tr("ipad.fab4539d26e0")) {
                Picker(L10n.tr("settings.historyDepth"), selection: $historyDepth) { ForEach([10,20,50,100], id: \.self) { Text("\($0)").tag($0) } }
                Text(L10n.tr("ipad.44b0de3df4ee")).font(.caption).foregroundStyle(.secondary)
                Toggle(L10n.tr("ipad.cfdca5c797a2"), isOn: Binding(get: { model.hdr }, set: { if $0 != model.hdr { model.toggleHDR() } }))
                Picker(L10n.tr("decoder.preference"), selection: Binding(get: { decoderPreference }, set: {
                    decoderPreference = $0
                    DecoderVersionPreference.setSetting($0)
                    model.render()
                    model.warmThumbnails(refreshExisting: true)
                })) {
                    ForEach(DecoderVersionPreference.Preference.allCases, id: \.self) { Text($0.title).tag($0) }
                }.accessibilityIdentifier("settings.decoderPreference")
                LabeledContent(L10n.tr("ipad.renderingBackend"), value: "Metal GPU")
            }
            Section(L10n.tr("ipad.78f0c369e5d9")) { Text(L10n.tr("ipad.51e00fe1586d")) }
            }
            MobileCacheSettings(model: model)
        }.navigationTitle(libraryOnly ? L10n.tr("ipad.260a1e306790") : L10n.tr("cameraBodies.generalTab"))
    }
}
struct MobileCapabilitiesView: View {
    @Environment(\.locale) private var interfaceLocale
    var body: some View {
        let _ = interfaceLocale // Rebuild plain translated strings on live language changes.
        List {
            Section(L10n.tr("ipad.55b316feaef9")) {
                ForEach([L10n.tr("ipad.c1ba68c57d4c"), L10n.tr("ipad.fe22a35e1b1c"), L10n.tr("ipad.6dc5f1a400a9"), L10n.tr("ipad.c1f6f488ea89"), L10n.tr("ipad.ac7e1ccf8554"), L10n.tr("ipad.e35913303306"), L10n.tr("ipad.39dc0ea10a0d"), L10n.tr("ipad.4b086f5834a2"), L10n.tr("ipad.de447aeacb20"), L10n.tr("ipad.ddc67faa51f3"), L10n.tr("ipad.d1c9377b9c59"), L10n.tr("ipad.3a75a6cf05ec"), L10n.tr("ipad.2ba0929fa987"), L10n.tr("ipad.d6e8a3aeecbd")], id: \.self) { Label($0, systemImage: "checkmark.circle") }
            }
            Section(L10n.tr("ipad.286c9246259e")) {
                ForEach([L10n.tr("ipad.9727fa56083a"), L10n.tr("ipad.69342490035c"), L10n.tr("ipad.7957a4a78ee1"), L10n.tr("ipad.4d7ece5cc8a2"), L10n.tr("ipad.6f4f713d2e26")], id: \.self) { Label($0, systemImage: "clock") }
            }
            Section { Text(L10n.tr("ipad.4fda75ebde27")) }
        }.navigationTitle(L10n.tr("ipad.ba7bc9604cf8"))
    }
}
#endif
