import PhotonsLocalization
import AppKit
import PhotonsFileAccess
import SwiftUI
import PhotonsPanorama
import PhotonsWorkspaceUI

@MainActor
public final class LCCWindowController: NSWindowController, NSWindowDelegate {
    private let model: LCCWindowModel
    var isBusy: Bool { model.busy }
    public var onClose: (() -> Void)?
    public var onExported: (URL, @escaping (String?) -> Void) -> Void {
        get { model.onExported }
        set { model.onExported = newValue }
    }
    public init(urls: [URL], library: CapturePositionLibrary? = nil) {
        model = LCCWindowModel(urls:urls, library:library)
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:1240,height:820),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        window.title = L10n.tr("4070f55d9a88"); window.minSize = NSSize(width:1000,height:650); window.isReleasedWhenClosed = false
        super.init(window:window); window.delegate = self; model.window = window
        window.contentView = NSHostingView(rootView:LCCWorkspaceView(model:model)); window.center(); model.load()
    }
    public required init?(coder:NSCoder) { fatalError("no nib") }
    public func windowWillClose(_ notification:Notification) { model.closed = true; model.cancelCorrection(); onClose?() }
}

@MainActor
final class LCCWindowModel: ObservableObject {
    let backReview = LCCBackReview()
    weak var window: NSWindow?
    var closed = false
    @Published var urls: [URL]
    @Published var scenes: [PanoramaSource] = []
    @Published var flats: [LCCInspection] = []
    @Published var assignments: [Int] = []
    @Published var busy = false
    @Published var status = ""
    @Published var error: String?
    @Published var selected = 0 { didSet { if oldValue != selected { backReview.reset() } } }
    @Published var saved = false
    @Published var sensorFormat = LCCSensorFormat() { didSet { if sensorFormat != oldValue { invalidateCorrection() } } }
    @Published var cameraBody=PanoramaCameraBody.alpa12Max
    @Published var bodyOrientation=PanoramaBodyOrientation.degrees0
    @Published var profileID = LCCLensProfile.builtInID.uuidString { didSet { if oldValue != profileID { backReview.reset() } } }
    private var pendingRecordedProfileID: UUID?
    @Published var shiftX = 0.0
    @Published var shiftY = 0.0
    @Published var positionConfirmed = false
    @Published var libraryReading: PanoramaShiftPosition?
    @Published var refine = true
    @Published var manifests:[Int:PanoramaManifest] = [:]
    @Published var profilePreview:PanoramaPlan?
    @Published var correctedManifest:PanoramaManifest?
    var hasBlendedPosition: Bool { correctedManifest?.weightedOffsets != nil }
    @Published var resolvedOffset:CGPoint?
    @Published var positionExplanation=""
    @Published var referenceFrame=0
    @Published var usePictureCenter=false
    private var uncorrectedPreview:PanoramaPlan?
    private var previewSourceURL: URL?
    @Published var showingOriginal = false
    var displayedPlan: PanoramaPlan? { showingOriginal ? uncorrectedPreview : profilePreview }
    let captureLibrary: CapturePositionLibrary?
    private let profileStore: LCCProfileStore
    private(set) var alignmentWindow:LCCAlignmentWindowController?
    private var resultWindow:NSWindow?
    private var reviewedPositions: [(URL,CGPoint)] = []
    private var reviewedSource: URL?
    private var exportWindow:PanoramaExportController?
    private var cancellation=PanoramaCancellation()
    func cancelCorrection() { cancellation.cancel(); alignmentWindow?.close() }
    var onExported: (URL, @escaping (String?) -> Void) -> Void = { _, done in done(nil) }

    private var sourceAccess: [FileAccess] = []
    private let queue = DispatchQueue(label:"Photons.lcc",qos:.userInitiated)
    init(urls: [URL], library: CapturePositionLibrary? = nil, profileStore: LCCProfileStore = .init()) {
        self.captureLibrary = library
        self.profileStore = profileStore
        sourceAccess = urls.map { FileAccessStore.shared.access(to: $0) }
        self.urls = sourceAccess.map(\.url)
    }
    func load() {
        busy = true; status = L10n.tr("5ce551a5f536")
        let urls = self.urls
        queue.async { [weak self] in
            do {
                let scenes = try urls.map { try PanoramaSource(url:$0) }
                var manifests:[Int:PanoramaManifest]=[:]
                for (i,url) in urls.enumerated() {if let manifest=try PanoramaManifest.read(from:url) {manifests[i]=manifest}}
                let records = LCCPairingStore().records().filter { urls.contains($0.scene) }
                let flatURLs = Array(Set(records.map(\.flat))).sorted { $0.lastPathComponent < $1.lastPathComponent }
                let flatAccess = flatURLs.map { FileAccessStore.shared.access(to: $0) }
                let flats = try flatAccess.map { try LCCInspector.inspect($0.url) }
                let assignments = urls.map { u in records.first(where: { $0.scene == u }).flatMap { r in flatURLs.firstIndex(of:r.flat) } ?? -1 }
                DispatchQueue.main.async {
                    guard let self, !self.closed else { return }
                    self.sourceAccess += flatAccess
                    self.manifests=manifests
                    self.scenes = scenes; self.selected=0; self.flats = flats; self.assignments = assignments; self.busy = false
                    self.saved = !scenes.isEmpty && assignments.allSatisfy { $0 >= 0 }
                    self.status = self.saved ? L10n.tr("cd392f12e4da") : L10n.tr("f3a2a43f5215")
                }
            } catch { DispatchQueue.main.async { self?.busy = false; self?.error = error.localizedDescription } }
        }
    }
    func choose(scenes:Bool) {
        guard let window else { return }
        let panel = NSOpenPanel(); panel.allowsMultipleSelection = true; panel.canChooseDirectories = false
        panel.message = scenes ? L10n.tr("a73473ed6b17") : L10n.tr("0f70ac46e5a3")
        panel.beginSheetModal(for:window) { [weak self] response in
            guard response == .OK, let self else { return }
            let urls = panel.urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            do { for url in urls { try FileAccessStore.shared.rememberSelection(url) } }
            catch { self.error = error.localizedDescription; return }
            self.sourceAccess += urls.map { FileAccessStore.shared.access(to: $0) }
            if scenes { self.urls = urls; self.saved = false; self.load() }
            else { self.addFlats(urls) }
        }
    }
    private func addFlats(_ urls:[URL]) {
        busy = true; status = L10n.tr("1a0105d45d33")
        let existing = Set(flats.map { $0.source.url })
        queue.async { [weak self] in
            do {
                let fresh = try urls.filter { !existing.contains($0) }.map { try LCCInspector.inspect($0) }
                DispatchQueue.main.async {
                    guard let self, !self.closed else { return }
                    self.flats += fresh; self.busy = false; self.saved = false
                    self.status = L10n.tr("dd01a5cc3a83")
                }
            } catch { DispatchQueue.main.async { self?.busy = false; self?.error = error.localizedDescription } }
        }
    }
    func pairInOrder(reverse:Bool) {
        guard scenes.count == flats.count else { return }
        let order = flats.indices.sorted { flats[$0].source.url.lastPathComponent.localizedStandardCompare(flats[$1].source.url.lastPathComponent) == .orderedAscending }
        let sourceOrder = scenes.indices.sorted { scenes[$0].url.lastPathComponent.localizedStandardCompare(scenes[$1].url.lastPathComponent) == .orderedAscending }
        let target = reverse ? Array(order.reversed()) : order
        for (s,f) in zip(sourceOrder,target) { assignments[s] = f }
        saved = false; status = L10n.tr("bffb62fbd550")
    }
    func issue(_ index:Int) -> String? {
        guard assignments.indices.contains(index), assignments[index]>=0, flats.indices.contains(assignments[index]) else { return L10n.tr("e7eb72afa632") }
        let f = assignments[index]
        if assignments.filter({ $0 == f }).count > 1 { return L10n.tr("caafba41957c") }
        return LCCInspector.incompatibility(scene:scenes[index],flat:flats[f].source)
    }
    var canSave: Bool { !busy && !scenes.isEmpty && scenes.indices.allSatisfy { issue($0) == nil } }
    private func backRequest(id: UUID?, source: PanoramaSource, manifest: PanoramaManifest?) -> LCCBackConfirmation? {
        guard let id, let summary = try? LCCProfileCodec.summary(at: profileStore.url(for: id)) else { return nil }
        return LCCBackConfirmation(profile: summary, cameras: manifest?.frames.map(\.camera) ?? [source.camera], sources: [source.url])
    }

    func correct(traditional:Bool) {
        guard !busy,scenes.indices.contains(selected) else {return}
        if traditional {guard canSave else {return};save()}
        let index=selected,source=sensorFormat.applying(to:scenes[index]),manifest=sceneGeometry
        guard sensorFormat.valid, !needsNativeGeometry else { return }
        let flat=traditional ? flats[assignments[index]].source.url:nil
        let id=UUID(uuidString:profileID),position=CGPoint(x:shiftX,y:shiftY),refine=self.refine
        let confirmation = traditional ? nil : backRequest(id: id, source: source, manifest: manifest)
        if backReview.requiresDecision(confirmation, resume: { [weak self] in self?.correct(traditional: traditional) }) { return }
        let suppliedPosition=positionConfirmed,body=cameraBody,orientation=bodyOrientation,reference=referenceFrame
        let pictureCenter=usePictureCenter, store=profileStore, reading=libraryReading
        busy=true;error=nil;status=L10n.tr("c7bbd14f9634");cancellation=PanoramaCancellation()
        let token=cancellation
        queue.async { [weak self] in
            do {
                let progress:PanoramaEngine.Progress={message in DispatchQueue.main.async {self?.status=message}}
                let plan:PanoramaPlan,provenance:PanoramaManifest
                var explanation="",solvedOffset:CGPoint?
                if let flat {
                    plan=try LCCCorrectionEngine.traditional(scene:source,flatURL:flat,cancellation:token,progress:progress)
                    var data=PanoramaManifest(plan:plan);data.correctionMethod="strict-flat-field";provenance=data
                } else {
                    guard let id else {throw PanoramaFailure(L10n.tr("18758dce1d62"))}
                    let profile=try store.load(id).withBackConfirmation(confirmation)
                    if let manifest {
                        let offset:CGPoint
                        if suppliedPosition {
                            let framePosition = profile.endStopCalibration?.position(forReading: position, body: manifest.cameraBody ?? body,
                                orientation: manifest.bodyOrientation) ?? position
                            guard let value=pictureCenter ? manifest.offset(pictureCenter:position):manifest.offset(reference:reference,position:framePosition) else {throw PanoramaFailure(L10n.tr("lcc.position.geometry"))}
                            offset=value;explanation=L10n.tr(pictureCenter ? "lcc.position.manualCenter":"lcc.position.manual")
                        } else {
                            let solution=try LCCCorrectionEngine.resolvePostProcessPosition(scene:source,manifest:manifest,profile:profile,cameraBody:body,pictureReading:reading,cancellation:token,progress:progress)
                            offset=solution.offsetMM;explanation=solution.explanation
                        }
                        let result=try LCCCorrectionEngine.postProcess(scene:source,manifest:manifest,profile:profile,
                            offset:offset,cameraBody:body,cancellation:token,progress:progress)
                        plan=result.plan;provenance=result.manifest
                        solvedOffset=result.manifest.profileOffsetMM
                    } else {
                        let result=try LCCCorrectionEngine.single(scene:source,profile:profile,position:suppliedPosition ? position:nil,refine:refine,physicalPosition:pictureCenter,reading:suppliedPosition ? nil:reading,body:body,orientation:orientation,cancellation:token,progress:progress)
                        plan=result.plan;provenance=PanoramaManifest(plan:plan)
                        solvedOffset=CGPoint(x:-result.position.x,y:-result.position.y)
                        if let offsets = provenance.weightedOffsets {
                            explanation=LCCWeightedOffset.explanation(for:offsets)
                        } else {
                            explanation=L10n.tr(suppliedPosition && !refine ? "lcc.position.manual":"lcc.position.estimated")
                        }
                    }
                }
                try LCCCorrectionEngine.validatePreview(plan)
                DispatchQueue.main.async {
                    guard let self,!self.closed,self.cancellation === token,(try? token.check()) != nil else {return}
                    self.busy=false;self.status=L10n.tr("f31f21c22b68")
                    if traditional {self.showResult(plan,manifest:provenance)}
                    else {
                        self.showingOriginal=false;self.profilePreview=plan;self.correctedManifest=provenance;self.resolvedOffset=solvedOffset;self.positionExplanation=explanation
                        self.updateReferencePosition()
                    }
                }
            } catch {DispatchQueue.main.async {guard (try? token.check()) != nil else {return};self?.busy=false;self?.error=error.localizedDescription}}
        }
    }
    func alignManually() {
        guard !busy, let base=uncorrectedPreview, scenes.indices.contains(selected), sensorFormat.valid, !needsNativeGeometry,
              let id=UUID(uuidString:profileID), alignmentWindow == nil else { return }
        let source=sensorFormat.applying(to:scenes[selected])
        let manifest=sceneGeometry
        guard manifest?.correctionApplied != true else { return }
        guard let sensor=manifest?.frames.first?.sensor ?? source.sensor else { error=L10n.tr("2b2e356aa95e"); return }
        let confirmation = backRequest(id: id, source: source, manifest: manifest)
        if backReview.requiresDecision(confirmation, resume: { [weak self] in self?.alignManually() }) { return }
        let body=cameraBody, orientation=bodyOrientation, store=profileStore
        let offset=manualStartingPoint(resolvedOffset ?? .zero)
        cancellation.cancel()
        let token=PanoramaCancellation()
        cancellation=token;busy=true;error=nil;status=L10n.tr("c7bbd14f9634")
        queue.async { [weak self] in
            do {
                let profile=try store.load(id).withBackConfirmation(confirmation)
                let render: (CGPoint, PanoramaCancellation) throws -> PanoramaPlan
                if let manifest {
                    render = { point, token in
                        try LCCCorrectionEngine.postProcess(scene:source,manifest:manifest,profile:profile,
                            offset:point,cameraBody:body,cancellation:token).plan
                    }
                } else {
                    let engine=PanoramaEngine()
                    let input = base.sources.first?.sensor == sensor ? base : try engine.singlePhoto(source,cancellation:token)
                    let session=try LCCEditingSession(plan:input,profile:profile,sensor:sensor,engine:engine,token:token,progress:{ _ in })
                    render = { point, token in
                        let plan=try engine.applyingLCC(session.preparedPlan,profile:profile,fields:session.fields,
                            offsetMM:point,sensor:sensor,crop:false,cancellation:token,rebuildSeams:false,
                            protectHighlights:false,
                            cameraBody:body,bodyOrientation:orientation)
                        try LCCCorrectionEngine.validatePreview(plan)
                        return plan
                    }
                }
                DispatchQueue.main.async {
                    guard let self,!self.closed,self.cancellation === token else { return }
                    self.busy=false;self.status=""
                    let editor=LCCAlignmentModel(plan:self.profilePreview ?? base,sensor:sensor,offset:offset,
                        explanation:nil,geometry:manifest,renderPreview:render) { [weak self] result in
                        guard let self,let point=result.lccState?.offsetMM else { return }
                        do {
                            self.correctedManifest=try manifest.map { try LCCCorrectionEngine.postProcessManifest($0,profile:profile,offset:point,cameraBody:body) } ?? PanoramaManifest(plan:result)
                        } catch { self.error=error.localizedDescription;return }
                        self.profilePreview=result;self.showingOriginal=false
                        self.resolvedOffset=point;self.positionConfirmed=true;self.refine=false
                        self.updateReferencePosition();self.positionExplanation=L10n.tr("lcc.position.manual")
                        self.status=L10n.tr("f31f21c22b68")
                    }
                    editor.beforeApply = { [weak self,weak editor] result,accept in
                        guard let self,let window=editor?.window,let point=result.lccState?.offsetMM else {accept();return}
                        do {
                            let solved=try manifest.map { try LCCCorrectionEngine.postProcessManifest($0,profile:profile,offset:point,cameraBody:body) } ?? PanoramaManifest(plan:result)
                            let proposal=try self.writeback(result,manifest:solved)
                            presentCaptureWriteback(proposal,in:window) {
                                self.reviewedPositions=CapturePositionWriteback.positions(plan:result,manifest:solved,standalone:true);self.reviewedSource=result.sources.first?.url;accept()
                            }
                        } catch {editor?.error=error.localizedDescription}
                    }
                    let controller=LCCAlignmentWindowController(model:editor)
                    controller.onClose={ [weak self] in self?.alignmentWindow=nil }
                    self.alignmentWindow=controller
                    if let window=self.window,let sheet=controller.window { window.beginSheet(sheet) }
                    else { controller.showWindow(nil) }
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self,!self.closed,self.cancellation === token else { return }
                    self.busy=false;self.error=error.localizedDescription
                }
            }
        }
    }

    var needsNativeGeometry: Bool {
        scenes.indices.contains(selected) && sensorFormat.needsGeometry(source:scenes[selected],embedded:manifests[selected])
    }
    var sceneGeometry: PanoramaManifest? {
        guard scenes.indices.contains(selected) else { return manifests[selected].map { sensorFormat.applying(to:$0) } }
        return sensorFormat.geometry(source:scenes[selected],embedded:manifests[selected],body:cameraBody,orientation:bodyOrientation)
    }
    var placementManifest:PanoramaManifest? {
        if needsNativeGeometry {return nil}
        if let manifest=correctedManifest ?? sceneGeometry { return manifest }
        return uncorrectedPreview.map { sensorFormat.applying(to:PanoramaManifest(plan:$0,bodyOrientation:bodyOrientation,cameraBody:cameraBody)) }
    }
    func invalidateCorrection() {
        showingOriginal=false;correctedManifest=nil;profilePreview=uncorrectedPreview
        if positionConfirmed {
            let position=CGPoint(x:shiftX,y:shiftY)
            let profile = LCCProfileLibraryModel.shared.profiles.first { $0.id.uuidString == profileID }
            let framePosition = profile?.resolvedEndStops?.position(forReading: position, body: placementManifest?.cameraBody ?? cameraBody,
                orientation: placementManifest?.bodyOrientation ?? bodyOrientation) ?? position
            resolvedOffset=usePictureCenter ? placementManifest?.offset(pictureCenter:position):placementManifest?.offset(reference:referenceFrame,position:framePosition)
            positionExplanation=L10n.tr(usePictureCenter ? "lcc.position.manualCenter":"lcc.position.manual")
        } else {
            let manifest=sceneGeometry
            resolvedOffset=manifest?.profileOffsetMM
            if resolvedOffset == nil,let manifest,let i=manifest.frames.firstIndex(where:{$0.shiftMM != nil}),let shift=manifest.frames[i].shiftMM {
                resolvedOffset=manifest.offset(reference:i,position:shift)
            }
            positionExplanation=L10n.tr(resolvedOffset == nil ? "lcc.position.relative":"lcc.position.recorded")
        }
    }
    func selectProfile(_ id: String) {
        pendingRecordedProfileID=nil;profileID=id;invalidateCorrection()
    }
    func useRecordedProfile(_ id: UUID?) {
        pendingRecordedProfileID=id
        resolveRecordedProfile(in:LCCProfileLibraryModel.shared.profiles)
    }
    func resolveRecordedProfile(in profiles: [LCCProfileSummary]) {
        guard let id=pendingRecordedProfileID,profiles.contains(where:{$0.id==id}) else {return}
        pendingRecordedProfileID=nil;profileID=id.uuidString;invalidateCorrection()
    }
    func movePlacement(_ index: Int, from start: CGPoint, to end: CGPoint) {
        guard !busy, start != end, let geometry=placementManifest,
              geometry.frames.indices.contains(index) else { return }
        let offset = resolvedOffset ?? .zero
        let next = CGPoint(x:offset.x - (end.x-start.x), y:offset.y - (end.y-start.y))
        guard let center=geometry.pictureCenter(offset:next) else { return }
        usePictureCenter=true; positionConfirmed=true; refine=false; libraryReading=nil
        shiftX=center.x; shiftY=center.y
        invalidateCorrection()
    }

    func selectReference(_ index:Int) {
        referenceFrame=index;usePictureCenter=false
        updateReferencePosition()
        if positionConfirmed {positionExplanation=L10n.tr("lcc.position.manual")}
    }
    func selectPictureCenter(_ selected:Bool) {
        usePictureCenter=selected;updateReferencePosition()
        if positionConfirmed {positionExplanation=L10n.tr(selected ? "lcc.position.manualCenter":"lcc.position.manual")}
    }
    func setPositionConfirmed(_ confirmed:Bool) {
        // Start from the displayed estimate, not stale fields from before the solve.
        if confirmed {
            updateReferencePosition()
            if hasBlendedPosition {
                let start=manualStartingPoint(CGPoint(x:shiftX,y:shiftY))
                shiftX=start.x;shiftY=start.y;refine=false
            }
        }
        libraryReading=nil;positionConfirmed=confirmed;invalidateCorrection()
    }
    private func manualStartingPoint(_ point: CGPoint) -> CGPoint {
        guard hasBlendedPosition else { return point }
        return CGPoint(x:libraryReading?.x == nil ? point.x.rounded() : point.x,
                       y:libraryReading?.y == nil ? point.y.rounded() : point.y)
    }
    private func updateReferencePosition() {
        let position:CGPoint
        if usePictureCenter {position=placementManifest?.pictureCenter(offset:resolvedOffset ?? .zero) ?? .zero}
        else {position=placementManifest?.position(of:referenceFrame,offset:resolvedOffset) ?? placementManifest?.relativePosition(of:referenceFrame) ?? .zero}
        shiftX=position.x;shiftY=position.y
    }
    func loadProfilePreview() {
        guard scenes.indices.contains(selected) else {return}
        let source=scenes[selected],manifest=manifests[selected]
        guard previewSourceURL != source.url || (uncorrectedPreview == nil && !busy) else { return }
        cancellation.cancel();cancellation=PanoramaCancellation();let token=cancellation
        if previewSourceURL != source.url {
            sensorFormat.configure(for:source,embedded:manifest)
            if needsNativeGeometry {error=L10n.tr("lcc.native.missing")}
        }
        previewSourceURL=source.url;showingOriginal=false
        profilePreview=nil;uncorrectedPreview=nil;correctedManifest=nil;referenceFrame=0;positionConfirmed=false;usePictureCenter=false
        if let manifest {
            bodyOrientation=manifest.bodyOrientation
            if let body=manifest.cameraBody {cameraBody=body}
        }
        var recordedProfile=manifest?.profileID
        do {
            let note = try captureLibrary?.annotation(source.url)
            libraryReading = note?.shiftReading
            if let body = CameraBodyStore().catalog().bodies.first(where: { $0.id == note?.bodyID }) { cameraBody = body }
            if let lens = note?.lensID.flatMap(UUID.init(uuidString:)) { recordedProfile=lens;profileID=lens.uuidString }
        }
        catch { libraryReading=nil;self.error=error.localizedDescription }
        resolvedOffset=manifest?.profileOffsetMM
        useRecordedProfile(recordedProfile)
        if let manifest {
            if resolvedOffset == nil,let i=manifest.frames.firstIndex(where:{$0.shiftMM != nil}),let shift=manifest.frames[i].shiftMM {
                resolvedOffset=manifest.offset(reference:i,position:shift)
            }
        }
        positionExplanation=L10n.tr(resolvedOffset == nil ? "lcc.position.relative":"lcc.position.recorded")
        busy=true;status=L10n.tr("5ce551a5f536")
        queue.async { [weak self] in
            do {
                let plan=try PanoramaEngine().singlePhoto(source,cancellation:token)
                DispatchQueue.main.async {
                    guard let self,!self.closed,(try? token.check()) != nil else {return}
                    self.profilePreview=plan;self.uncorrectedPreview=plan;self.busy=false;self.status=""
                    self.selectReference(0)
                    if let reading = self.libraryReading {
                        self.usePictureCenter = self.sceneGeometry != nil
                        self.shiftX = reading.x ?? self.shiftX; self.shiftY = reading.y ?? self.shiftY
                        self.positionConfirmed = reading.point != nil
                        if self.positionConfirmed { self.refine = false; self.invalidateCorrection() }
                        self.positionExplanation = L10n.tr("lcc.libraryReading",reading.x.map { String($0) } ?? "?",reading.y.map { String($0) } ?? "?")
                    }
                }
            } catch {DispatchQueue.main.async {guard (try? token.check()) != nil else {return};self?.busy=false;self?.error=error.localizedDescription}}
        }
    }
    private func writeback(_ plan:PanoramaPlan,manifest:PanoramaManifest) throws -> CapturePositionWriteback? {
        let positions=CapturePositionWriteback.positions(plan:plan,manifest:manifest,standalone:true)
        return try CapturePositionWriteback(library:captureLibrary,positions:positions)
    }
    func exportProfileCorrection() {
        guard let plan=profilePreview,let manifest=correctedManifest,let window,!busy else {return}
        let controller=PanoramaExportController(plan:plan,manifest:manifest)
        controller.captureWriteback = { [weak self] in
            guard let self else {return nil}
            if self.reviewedSource == plan.sources.first?.url, self.reviewedPositions.elementsEqual(CapturePositionWriteback.positions(plan:plan,manifest:manifest,standalone:true),by: ==) {return nil}
            return try self.writeback(plan,manifest:manifest)
        }
        controller.model.preset.nameTemplate=sourceNameForLCC(plan)
        controller.onExported=onExported
        controller.onQueued={ [weak self] in self?.window?.close() }
        exportWindow=controller;controller.present(in:window)
    }
    private func showResult(_ plan:PanoramaPlan,manifest:PanoramaManifest) {
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:1000,height:760),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
        window.title=L10n.tr("a68e350ac627");window.isReleasedWhenClosed=false
        window.contentView=NSHostingView(rootView:LCCResultView(plan:plan,post:manifest.correctionMethod=="rendered-rgb-post-correction") { [weak self,weak window] in
            guard let self,let window else {return}
            let controller=PanoramaExportController(plan:plan,manifest:manifest)
            controller.model.preset.nameTemplate=sourceNameForLCC(plan)
            controller.onExported=self.onExported
            controller.onQueued={ [weak window] in window?.close() }
            self.exportWindow=controller;controller.present(in:window)
        })
        resultWindow=window;window.center();window.makeKeyAndOrderFront(nil)
    }
    func save() {
        guard canSave else { return }
        do {
            let pairs = try scenes.indices.map { try LCCPairRecord(scene:scenes[$0].url,flat:flats[assignments[$0]].source.url,confirmed:true) }
            try LCCPairingStore().save(pairs); saved = true; status = L10n.tr("412e76858234")
        } catch { self.error = error.localizedDescription }
    }
}

private struct LCCPairingView: View {
    @ObservedObject var model:LCCWindowModel
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                VStack(alignment:.leading,spacing:5) {
                    Text(L10n.tr("6abae60810ba")).font(.title.bold())
                    Text(L10n.tr("6d38f48f99b2")).foregroundStyle(.secondary)
                }
                Spacer()
                Button(L10n.tr("71a78a42af7e")) { model.choose(scenes:true) }
                Button(L10n.tr("46dd6450d88b")) { model.choose(scenes:false) }.buttonStyle(.borderedProminent).tourTarget("flat.select")
            }
            HStack {
                Text(L10n.tr("1240efcb239a" , String(describing: (model.scenes.count)), String(describing: (model.flats.count)))).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(L10n.tr("55a7bf2a5c93")) { model.pairInOrder(reverse:false) }.disabled(model.scenes.isEmpty || model.scenes.count != model.flats.count)
                Button(L10n.tr("62f4f9bd810b")) { model.pairInOrder(reverse:true) }.disabled(model.scenes.isEmpty || model.scenes.count != model.flats.count)
            }.tourTarget("flat.pair")
            LCCSensorFormatPicker(format:$model.sensorFormat,recorded:model.scenes.indices.contains(model.selected) ? model.scenes[model.selected].sensor : nil)
            HSplitView {
                ScrollView {
                    VStack(spacing:8) {
                        if model.scenes.isEmpty { Text(L10n.tr("980c8f04383a")).foregroundStyle(.secondary).padding(30) }
                        ForEach(model.scenes.indices,id:\.self) { i in
                            VStack(alignment:.leading,spacing:8) {
                                HStack { Text(model.scenes[i].url.lastPathComponent).font(.headline); Spacer(); if model.saved { Image(systemName:"checkmark.circle.fill").foregroundStyle(.green) } }
                                Picker(L10n.tr("727e74b0c370"),selection:Binding(get:{ model.assignments[i] },set:{ model.assignments[i] = $0; model.selected = i; model.saved = false })) {
                                    Text(L10n.tr("da590a8fe3ce")).tag(-1)
                                    ForEach(model.flats.indices,id:\.self) { f in Text(model.flats[f].source.url.lastPathComponent).tag(f) }
                                }
                                if let issue = model.issue(i) { Text(issue).font(.caption).foregroundStyle(.orange) }
                                else { Text(L10n.tr("da7aa9bc8f48")).font(.caption).foregroundStyle(.secondary) }
                            }.padding(12).background(i == model.selected ? Color.accentColor.opacity(0.1):Color.secondary.opacity(0.07),in:RoundedRectangle(cornerRadius:8))
                                .onTapGesture { model.selected = i }
                        }
                    }.padding(4)
                }.frame(minWidth:360)
                VStack(alignment:.leading,spacing:12) {
                    if model.assignments.indices.contains(model.selected), model.flats.indices.contains(model.assignments[model.selected]) {
                        let flat = model.flats[model.assignments[model.selected]]
                        Text(flat.source.url.lastPathComponent).font(.headline)
                        if let cg = flat.thumbnail { Image(decorative:cg,scale:1).resizable().aspectRatio(contentMode:.fit) }
                        Text(flat.source.camera).font(.caption)
                        Text("\(Int(flat.source.size.width)) × \(Int(flat.source.size.height))").font(.caption).foregroundStyle(.secondary)
                        Text(flat.message).font(.callout).foregroundStyle(flat.likelyFlat ? Color.secondary:Color.orange)
                    } else { Text(L10n.tr("0d3a4952e5a8")).foregroundStyle(.secondary).frame(maxWidth:.infinity,maxHeight:.infinity) }
                    Spacer()
                    Text(L10n.tr("03bcfaea2fab")).font(.caption).foregroundStyle(.secondary)
                }.padding(12).frame(minWidth:280)
            }
            Divider()
            HStack {
                if model.busy { ProgressView().controlSize(.small) }
                Text(model.status).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button(L10n.tr("3077d89627b1")) { model.correct(traditional:true) }.disabled(!model.canSave || !model.sensorFormat.valid)
                Button(L10n.tr("8234d1bf247e")) { model.save() }.buttonStyle(.borderedProminent).disabled(!model.canSave)
            }.tourTarget("flat.apply")
        }.padding(24).disabled(model.busy)
            .alert(L10n.tr("29d1945ab067"),isPresented:Binding(get:{ model.error != nil },set:{ if !$0 { model.error = nil } })) { Button(L10n.tr("f867f3417859")) { model.error = nil } } message: { Text(model.error ?? "") }
    }
}

private struct LCCWorkspaceView: View {
    @ObservedObject var model:LCCWindowModel
    @State private var selection = 0
    @State private var inspected = false
    var body:some View {
        VStack(spacing:0) {
            HStack {
                Picker(L10n.tr("2028834f2b6b"),selection:$selection) {
                    Text(L10n.tr("17b409bc4ecb")).tag(0);Text(L10n.tr("36be15abd92b")).tag(1)
                }.pickerStyle(.segmented).frame(width:380).tourTarget("lcc.method")
                ToolTutorialButton()
                Spacer()
                Button(L10n.tr("bba6488b8640")) {
                    LCCProfileLibraryWindowController.shared.open(select:UUID(uuidString:model.profileID))
                }.accessibilityIdentifier("lcc.manageProfiles")
            }.padding(.horizontal,24).padding(.top,16)
            if selection==0 {LCCPairingView(model:model)} else {LCCProfileCorrectionView(model:model)}
        }.onChange(of:model.scenes.map(\.url), initial:true) { _, _ in
            if !model.manifests.isEmpty || model.scenes.contains(where: \.suggestsNativePanorama) { selection=1 }
            if model.urls.isEmpty || !model.scenes.isEmpty { inspected=true }
        }
            .onChange(of:model.error, initial:true) { _, error in if error != nil { inspected=true } }
            .firstVisitTutorial(selection == 0 ? .lccFlat : .lccProfile, ready:inspected)
            .onAppear { LCCProfileLibraryModel.shared.ensureLoaded() }

    }
}

private func sourceNameForLCC(_ plan:PanoramaPlan)->String {
    (plan.sources.first?.url.deletingPathExtension().lastPathComponent ?? "Photo")+"_lcc"
}
private struct LCCResultView:View {
    let plan:PanoramaPlan
    let post:Bool
    let export:()->Void
    var body:some View {
        VStack {
            if let image=plan.preview {PanoramaHDRPreview(image:image).frame(maxWidth:.infinity,maxHeight:.infinity)}
            HStack {
                Text(post ? L10n.tr("7b9fc5d84c0d"):L10n.tr("d098a748d520"))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer();Button(L10n.tr("1405051c6675") + PhotonsBilling.omniSuffix,action:export).buttonStyle(.borderedProminent)
            }.padding()
        }
    }
}
struct LCCProfileCorrectionView:View {
    @ObservedObject var model:LCCWindowModel
    @ObservedObject private var library = LCCProfileLibraryModel.shared
    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:0) {
                ZStack {
                    Color(nsColor:.canvasMatte)
                    if let plan=model.displayedPlan, let image=plan.preview {
                        PanoramaHDRPreview(image:image,outputPixels:plan.outputSize)
                    } else {Text(L10n.tr("lcc.preview.empty")).foregroundStyle(.secondary)}
                    if model.busy {ProgressView().padding(16).background(.regularMaterial,in:RoundedRectangle(cornerRadius:8))}
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
                Divider()
                ScrollView {
                    VStack(alignment:.leading,spacing:18) {
                        Text(L10n.tr("36be15abd92b")).font(.title2.bold())
                        Button(L10n.tr("ac8ccd7914cd")) {model.choose(scenes:true)}.disabled(model.busy)
                        Picker(L10n.tr("7b50017ae47e"),selection:$model.selected) {
                            ForEach(model.scenes.indices,id:\.self) {Text(model.scenes[$0].url.lastPathComponent).tag($0)}
                        }.disabled(model.busy)
                        Picker(L10n.tr("5c30b533510f"),selection:Binding(get:{model.profileID},set:{model.selectProfile($0)})) {
                            ForEach(library.profiles) {Text($0.name).tag($0.id.uuidString)}
                        }.disabled(model.busy).tourTarget("profile.gear")
                        Divider()
                        CameraBodyPicker(selection:Binding(get:{model.cameraBody},set:{
                            model.cameraBody=$0;model.bodyOrientation=$0.canonicalOrientation(model.bodyOrientation);model.invalidateCorrection()
                        })).disabled(model.busy)
                        PanoramaBodyOrientationPicker(cameraBody:model.cameraBody,selection:Binding(get:{model.bodyOrientation},set:{model.bodyOrientation=$0;model.invalidateCorrection()}))
                            .disabled(model.busy)
                        LCCSensorFormatPicker(format:$model.sensorFormat,recorded:model.manifests[model.selected]?.frames.first?.sensor ?? (model.scenes.indices.contains(model.selected) ? model.scenes[model.selected].sensor : nil))
                            .disabled(model.busy)
                        LCCNativePanoramaPicker(format:$model.sensorFormat,hasGeometry:model.manifests[model.selected]?.frames.allSatisfy { $0.sensor != nil } == true,missing:model.needsNativeGeometry)
                            .disabled(model.busy)
                        placement
                        Divider()
                        Text(L10n.tr("lcc.position.title")).font(.headline)
                        Text(model.positionExplanation).font(.caption).foregroundStyle(.secondary)
                        if model.manifests[model.selected] != nil {
                            Picker(L10n.tr("lcc.position.reference"),selection:Binding(get:{model.usePictureCenter},set:{model.selectPictureCenter($0)})) {
                                Text(L10n.tr("lcc.position.frame")).tag(false)
                                Text(L10n.tr("lcc.position.center")).tag(true)
                            }.pickerStyle(.segmented).disabled(model.busy)
                        }
                        Toggle(L10n.tr(model.usePictureCenter ? "lcc.position.useCenter":"lcc.position.useReference"),isOn:Binding(get:{model.positionConfirmed},set:{model.setPositionConfirmed($0)}))
                            .toggleStyle(.checkbox).disabled(model.busy)
                        if !model.hasBlendedPosition {
                            HStack {
                                TextField("X (mm)",value:Binding(get:{model.shiftX},set:{model.shiftX=$0;model.invalidateCorrection()}),format:.number.precision(.fractionLength(2)))
                                TextField("Y (mm)",value:Binding(get:{model.shiftY},set:{model.shiftY=$0;model.invalidateCorrection()}),format:.number.precision(.fractionLength(2)))
                            }.textFieldStyle(.roundedBorder).disabled(!model.positionConfirmed || model.busy)
                        }
                        if model.manifests[model.selected] == nil {
                            Toggle(L10n.tr("3d0cb62afa54"),isOn:Binding(get:{model.refine},set:{model.refine=$0;model.invalidateCorrection()})).disabled(model.busy)
                        }
                        Text(L10n.tr("lcc.position.hint")).font(.caption).foregroundStyle(.secondary)
                        if let manifest=model.manifests[model.selected] {
                            Text(L10n.tr("6255d52c9bfe",String(manifest.frames.count),manifest.profileName ?? L10n.tr("854f821696ae"))).font(.caption)
                            Text(manifest.correctionApplied ? L10n.tr("14f6c2f69469"):L10n.tr("7b9fc5d84c0d")).font(.caption).foregroundStyle(.secondary)
                            if !manifest.correctionApplied {
                                Label(L10n.tr("lcc.post.approximation"),systemImage:"exclamationmark.triangle")
                                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
                                if manifest.options.matchExposure && manifest.photometricFields == nil {
                                    Text(L10n.tr("lcc.post.legacyPhotometry")).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }.padding(20)
                }.frame(width:370)
            }
            Divider()
            HStack {
                if model.correctedManifest != nil {
                    LCCPreviewComparison(showingOriginal:$model.showingOriginal).frame(maxWidth:240)
                }
                Text(model.status).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                Button(L10n.tr("3a579ac6686e")) { model.alignManually() }
                    .disabled(model.busy || !model.sensorFormat.valid || model.placementManifest == nil || model.manifests[model.selected]?.correctionApplied == true)
                    .accessibilityIdentifier("lcc.alignment.open").tourTarget("profile.manual")
                Button(L10n.tr("lcc.preview.calculate")) {model.correct(traditional:false)}
                    .disabled(model.busy || model.needsNativeGeometry || !model.sensorFormat.valid || model.scenes.isEmpty || model.manifests[model.selected]?.correctionApplied == true)
                    .accessibilityIdentifier("lcc.calculate").tourTarget("lcc.solve")
                Button(L10n.tr("1405051c6675") + PhotonsBilling.omniSuffix) {model.exportProfileCorrection()}
                    .buttonStyle(.borderedProminent).disabled(model.busy || model.correctedManifest == nil)
                    .accessibilityIdentifier("lcc.export").tourTarget("profile.result")
            }.padding(16)
        }
        .lccBackReview(model.backReview)
        .onAppear {model.loadProfilePreview()}
        .onReceive(library.$profiles) { model.resolveRecordedProfile(in: $0) }
        .onChange(of:model.needsNativeGeometry) { _, missing in
            if missing { model.error=L10n.tr("lcc.native.missing") }
        }
        .onChange(of:model.selected) {_,_ in model.loadProfilePreview()}
        .onChange(of:model.scenes.map(\.url)) {_,_ in model.loadProfilePreview()}
        .alert(L10n.tr("91a5d44e3599"),isPresented:Binding(get:{model.error != nil},set:{if !$0 {model.error=nil}})) {Button(L10n.tr("f867f3417859")) {model.error=nil}} message:{Text(model.error ?? "")}
    }
    @ViewBuilder private var placement:some View {
        if let manifest=model.placementManifest {
            let offset=model.resolvedOffset
            let frames=manifest.frames.indices.compactMap {i -> CapturePositionDiagram.Frame? in
                guard let footprint=manifest.frames[i].footprint,
                      let center=manifest.position(of:i,offset:offset) ?? manifest.relativePosition(of:i) else {return nil}
                return .init(name:manifest.frames[i].filename,center:center,sensor:.init(width:footprint.width,height:footprint.height,source:""),sourceIndex:i)
            }
            if let size=manifest.visiblePhysicalSize {
                Text(String(format:L10n.tr("lcc.native.size"),size.width,size.height)).font(.caption)
            }
            CapturePositionDiagram(frames:frames,travelSensor:manifest.frames.first?.sensor,
                pictureCorners:model.sceneGeometry == nil ? [] : [CGPoint(x:0,y:0),CGPoint(x:1,y:0),CGPoint(x:1,y:1),CGPoint(x:0,y:1)].compactMap {
                    manifest.physicalPoint(u:$0.x,v:$0.y).map { CGPoint(x:$0.x-(offset?.x ?? 0),y:$0.y-(offset?.y ?? 0)) }
                },cameraBody:model.cameraBody,orientation:model.bodyOrientation,
                absolute:offset != nil,selected:model.usePictureCenter ? -1:model.referenceFrame,
                showsShiftValues:!model.hasBlendedPosition,movesTogether:true,
                onMove:model.movePlacement) {model.selectReference($0)}
                .disabled(model.busy)
                .frame(height:260).padding(8).background(.primary.opacity(0.025),in:RoundedRectangle(cornerRadius:10))
            VStack(alignment:.leading,spacing:6) {
                ForEach(manifest.frames.indices,id:\.self) {i in
                    let p=manifest.position(of:i,offset:offset) ?? manifest.relativePosition(of:i)
                    Button {model.selectReference(i)} label: {
                        HStack {
                            Text(manifest.frames[i].filename).lineLimit(1)
                            Spacer()
                            if model.hasBlendedPosition { Text(L10n.tr("lcc.position.approximateCenter")) }
                            else if let p {Text(String(format:offset == nil ? "Δ %+.1f, %+.1f mm":"%+.1f, %+.1f mm",p.x,p.y)).monospacedDigit()}
                        }.font(.caption).foregroundStyle(!model.usePictureCenter && model.referenceFrame==i ? Color.accentColor:Color.primary)
                    }.buttonStyle(.plain).disabled(model.busy)
                }
                if model.manifests[model.selected] != nil,let center=manifest.pictureCenter(offset:offset ?? .zero) {
                    Button {model.selectPictureCenter(true)} label: {
                        HStack {
                            Text(L10n.tr("lcc.position.center"));Spacer()
                            Text(String(format:offset == nil ? "Δ %+.1f, %+.1f mm":"%+.1f, %+.1f mm",center.x,center.y)).monospacedDigit()
                        }.font(.caption).foregroundStyle(model.usePictureCenter ? Color.accentColor:Color.primary)
                    }.buttonStyle(.plain).disabled(model.busy)
                }
            }
        }
    }
}
