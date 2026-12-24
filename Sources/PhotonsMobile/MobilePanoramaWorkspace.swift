#if os(iOS)
import PhotonsLocalization
import SwiftUI
import PhotonsCore
import PhotonsPanorama
import PhotonsWorkspaceUI

/// The last successfully applied physical layout. Selection alone does not invalidate alignment.
struct MobilePanoramaLayout: Equatable {
    var positions: [Int: CGPoint]
    var hints: [Int: PanoramaShiftHint] = [:]
    var resolvedHints: [Int: PanoramaShiftPosition] = [:]
    var bindings = PanoramaAxisBindings()
    var body: PanoramaCameraBody
    var orientation: PanoramaBodyOrientation
    var sensorWidth: Double
    var sensorHeight: Double
    var manualSensor: Bool
    var guided: Bool
}

/// Choosing a capture model is required before registration starts.
struct MobilePanoramaFlow: View {
    @Environment(\.locale) private var interfaceLocale
    @ObservedObject var model: MobileWorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @State private var mode: PanoramaRegistrationMode?
    var body: some View {
        let _ = interfaceLocale // Rebuild plain translated strings on live language changes.
        Group {
            if let mode { MobilePanoramaWorkspace(model: model, mode: mode) }
            else {
                NavigationStack {
                    VStack(alignment: .leading, spacing: 24) {
                        Text(L10n.tr("ipad.5751afd037c5")).font(.largeTitle.weight(.semibold))
                        Text(L10n.tr("ipad.261d16b51159")).foregroundStyle(.secondary)
                        choice(.shift, title: L10n.tr("ipad.b71c15ebb55f"), icon: "arrow.up.and.down.and.arrow.left.and.right", detail: L10n.tr("ipad.02328ac07839"))
                        choice(.perspective, title: L10n.tr("ipad.7899ba345db2"), icon: "perspective", detail: L10n.tr("ipad.407b4cb69332"))
                        ToolTutorialButton()
                        Spacer()
                    }.frame(maxWidth: 760).padding(36).frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(white: 0.075)).navigationTitle(L10n.tr("ipad.2be61912014b")).navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.tr("3fd47edce45b")) { dismiss() } } }
                }.firstVisitTutorial(.panoramaMode)
            }
        }.preferredColorScheme(.dark).tint(.orange)
    }
    private func choice(_ value: PanoramaRegistrationMode, title: String, icon: String, detail: String) -> some View {
        Button { mode = value } label: {
            HStack(spacing: 20) {
                Image(systemName: icon).font(.largeTitle).frame(width: 64)
                VStack(alignment: .leading, spacing: 8) { Text(title).font(.title2.weight(.semibold)); Text(detail).font(.body).foregroundStyle(.secondary) }
                Spacer(); Image(systemName: "chevron.right")
            }.padding(26).frame(maxWidth: .infinity, alignment: .leading).background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 18))
        }.buttonStyle(.plain).accessibilityIdentifier("choose-panorama-\(value.rawValue)").tourTarget("mode."+value.rawValue)
    }
}

struct MobilePanoramaWorkspace: View {
    @Environment(\.locale) private var interfaceLocale
    @ObservedObject var model: MobileWorkspaceModel
    @StateObject private var guide = GuidedTour()
    @Environment(\.dismiss) private var dismiss
    private let photos: [MobilePhoto]
    private let mode: PanoramaRegistrationMode
    @State private var sources: [PanoramaSource] = []
    @State private var positions: [Int: CGPoint] = [:]
    @State private var hints: [Int: PanoramaShiftHint] = [:]
    @State private var bindings = PanoramaAxisBindings()
    @State private var bindingSelection = PanoramaBindingSelection()
    @State private var selectedFrame = 0
    @State private var bodyType = PanoramaCameraBody.alpa12Max
    @State private var orientation = PanoramaBodyOrientation.degrees0
    @State private var options = PanoramaOptions()
    @State private var sensorWidth = 43.8
    @State private var sensorHeight = 32.9
    @State private var manualSensor = false
    @State private var guided = false
    @State private var appliedLayout: MobilePanoramaLayout?
    @State private var appliedSelection = 0
    @State private var appliedProfileID: UUID?
    @State private var placing = false
    @State private var export = false
    @State private var exportSaved = false
    @State private var confirmingDiscard = false
    private var needsDiscardConfirmation: Bool { !exportSaved && (model.plan?.sources.count ?? 0) > 1 }
    private func closeWorkspace() {
        if model.busy { model.cancel() }
        dismiss()
    }
    @StateObject private var backReview = LCCBackReview()
    @State private var profileID: UUID?
    @State private var cropToLCC = false
    private func correctWithSelectedProfile() {
        guard let profileID, let plan = model.plan else { return }
        let confirmation = model.profiles.first(where: { $0.id == profileID }).flatMap {
            LCCBackConfirmation(profile: $0, cameras: plan.sources.map(\.camera), sources: plan.sources.map(\.url))
        }
        if backReview.requiresDecision(confirmation, resume: { correctWithSelectedProfile() }) { return }
        let offset = selectedReference?.profileOffset(in: plan, sensor: sensor)
        model.correctPanorama(profileID: profileID, offset: offset, body: bodyType, orientation: orientation,
                              shiftHints: activeHints, sensor: sensor, cropToCoverage: cropToLCC, confirmation: confirmation)
    }
    private var layout: MobilePanoramaLayout {
        .init(positions: positions, hints: hints, resolvedHints: activeHints, bindings: bindings, body: bodyType, orientation: orientation, sensorWidth: sensorWidth,
              sensorHeight: sensorHeight, manualSensor: manualSensor, guided: guided)
    }
    private var previewStatus: PanoramaPreviewStatus {
        model.plan?.previewStatus(for: options, mode: mode, alignmentChanged: appliedLayout != layout) ?? .needsAlignment
    }
    private var cropNeedsUpdate: Bool { cropToLCC != (model.plan?.lccState?.cropRect != nil) }
    private var sensor: SensorSize { .init(width: sensorWidth, height: sensorHeight, source: manualSensor ? "Manual" : "Source metadata") }
    private var validSensor: Bool { sensorWidth.isFinite && sensorHeight.isFinite && sensorWidth > 0 && sensorHeight > 0 && sensorWidth < 200 && sensorHeight < 200 }

    init(model: MobileWorkspaceModel, mode: PanoramaRegistrationMode) {
        self.model = model
        self.mode = mode
        photos = model.selectedPhotos
    }
    var body: some View {
        let _ = interfaceLocale // Rebuild plain translated strings on live language changes.
        NavigationStack {
            GeometryReader { geometry in
                VStack(spacing: 0) {
                    if model.busy {
                        HStack {
                            if let fraction = model.progress { ProgressView(value: fraction).frame(width: 130) } else { ProgressView() }
                            Text(model.status).font(.caption).lineLimit(1); Spacer()
                            Button(L10n.tr("ipad.a1d26b85bf20")) { model.cancel() }
                        }.padding(12)
                    }
                    if geometry.size.width >= 750 {
                        HStack(spacing: 0) { preview; Divider(); controls.frame(width: 340) }
                    } else {
                        VStack(spacing: 0) { preview.frame(height: geometry.size.height * 0.42); Divider(); controls }
                    }
                    Divider()
                    HStack {
                        if model.plan != nil, let size = model.canvasSize {
                            Text(L10n.tr("ipad.373e02dc1d14", String(Int(size.width)), String(Int(size.height)), String(photos.count))).font(.caption)
                        }
                        Spacer()
                        Button(L10n.tr("ipad.157f52f85cb4") + PhotonsBilling.omniSuffix) { export = true }
                            .buttonStyle(.borderedProminent).disabled(previewStatus != .current || model.busy || model.rendering || cropNeedsUpdate)
                            .accessibilityIdentifier("panorama-export")
                            .tourTarget("panorama.export",in: guide)
                    }.padding(14)
                }.background(Color(white: 0.075))
            }
            .navigationTitle(mode == .shift ? L10n.tr("ipad.b71c15ebb55f") : L10n.tr("ipad.7899ba345db2")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("3fd47edce45b")) {
                        if needsDiscardConfirmation { confirmingDiscard = true }
                        else { closeWorkspace() }
                    }.accessibilityIdentifier("close-panorama")
                }
                ToolbarItem(placement: .primaryAction) {
                    HStack(spacing: 8) {
                        Button(model.hdr ? "HDR" : "SDR") { model.toggleHDR() }.disabled(model.busy).accessibilityIdentifier("panorama-display-mode")
                            .tourTarget("panorama.hdr",in: guide)
                        TourButton { guide.start(MobileGuideSteps.panorama(shift: mode == .shift)) }
                            .disabled(model.busy).accessibilityIdentifier("panorama-guide")
                    }
                }
            }
        }.preferredColorScheme(.dark).tint(.orange)
        .task {
            guide.firstVisit(mode == .shift ? .shiftWorkspace : .perspectiveWorkspace,steps:MobileGuideSteps.panorama(shift:mode == .shift))
            model.plan = nil; model.manifest = nil; model.frame = nil; model.error = nil
            do {
                sources = try await model.engine.sourceInfo(photos)
                try Task.checkCancellation()
                if let known = sources.first?.sensor { sensorWidth = known.width; sensorHeight = known.height }
                else { manualSensor = true }
                positions = Dictionary(uniqueKeysWithValues: photos.indices.map { ($0, CGPoint.zero) })
                profileID = model.profiles.first?.id
                if mode == .shift {
                    let library = try await model.engine.capturePositions(photos)
                    hints = try library.hints(for:photos.map(\.url))
                    let gear = try library.equipment(for: photos.map(\.url))
                    if let body = gear.body { bodyType = body }
                    if let lens = gear.lens, model.profiles.contains(where: { $0.id == lens }) { profileID = lens }
                    guided = !hints.isEmpty
                }
                align()
            } catch { model.error = error.localizedDescription }
        }
        .onChange(of: model.busy) { _,busy in
            if !busy, previewStatus == .current, model.error == nil, let plan = model.plan, let lcc = plan.lccState {
                positions = framePositions(plan, offset: lcc.offsetMM)
                rememberLayout()
            }
        }
        .interactiveDismissDisabled(needsDiscardConfirmation)
        .alert(L10n.tr("subscription.discardTitle"), isPresented: $confirmingDiscard) {
            Button(L10n.tr("subscription.keep"), role: .cancel) {}
            Button(L10n.tr("subscription.discard"), role: .destructive) { closeWorkspace() }
        } message: { Text(L10n.tr("subscription.discardMessage")) }
        .sheet(isPresented:$placing) {
            PanoramaPlacementEditor(urls:photos.map(\.url),bindings:bindings,hints:activeHints,
                sensor:manualSensor ? sensor : nil,options:options,previous:previewStatus == .current ? model.plan : nil) { plan in
                cropToLCC = false
                model.acceptPlacement(plan,onAligned:accept)
            }
        }
        .sheet(isPresented: $export, onDismiss: {
            if exportSaved { dismiss() }
        }) {
            NavigationStack {
                MobileExportSheet(model: model, cropUncovered: model.cropUncovered, onExport: { exportSaved = true })
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.tr("3fd47edce45b")) { export = false }.disabled(model.busy).accessibilityIdentifier("close-panorama-export") } }
            }.preferredColorScheme(.dark).firstVisitTutorial(.panoramaExport)
        }
        .lccBackReview(backReview)
        .onChange(of: profileID) { _, _ in backReview.reset() }
        .alert(L10n.tr("ipad.2be61912014b"), isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button(L10n.tr("slices.ok")) { model.error = nil }
        } message: { Text(model.error ?? "") }
        .tourOverlay(guide)
    }
    private var preview: some View {
        VStack(spacing: 0) {
            ZStack {
                Color(white: 0.055)
                if model.plan != nil, let frame = model.frame {
                    MobilePhotoCanvas(image: frame.image, hdr: model.hdr, identity: "panorama-workspace",accessibilityID: "panorama-preview",
                                      fullSize: frame.fullSize.map { CGSize(width: $0.width, height: $0.height) } ?? model.canvasSize,
                                      detail: model.detailFrame,detailStatus: model.detailStatus,onViewportChange: { model.requestDetail($0) })
                        .padding(20)
                    if previewStatus != .current { Text(L10n.tr("ipad.88fd9edaed0d")).font(.caption).padding(12).background(.ultraThinMaterial, in: Capsule()).frame(maxHeight: .infinity, alignment: .bottom).padding() }
                } else {
                    ContentUnavailableView(L10n.tr("slices.preview"), systemImage: "pano", description: Text(model.busy ? L10n.tr("ipad.25afb41e1b07") : L10n.tr("ipad.0d16cdbf4439")))
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottomLeading) {
                if let histogram=model.frame?.histogram,model.plan != nil {
                    MobilePanoramaHistogram(histogram:histogram,hdr:model.hdr)
                        .tourTarget("panorama.histogram",in: guide).padding(12)
                }
            }
            .tourTarget("panorama.preview",in: guide)
            if model.plan?.isRegistered == true {
                Divider()
                VStack(spacing: 6) {
                    HStack(alignment: .center,spacing: 20) {
                        MobileSlider(title: L10n.tr("ipad.81aa08939843"),value: toneBinding(\.exposureEV),range: -4...4,step: 0.05,
                                     reset: { toneBinding(\.exposureEV).wrappedValue = PanoramaToneSettings.panoramaDefault.exposureEV }, commit: {})
                            .accessibilityIdentifier("panorama-exposure")
                        MobileSlider(title: L10n.tr("panorama.tone.highlights"),value: Binding(get: {
                            log2(model.plan?.tone.highlightHeadroom ?? 4)
                        },set: { value in
                            var tone = model.plan?.tone ?? .panoramaDefault
                            tone.highlightHeadroom = pow(2,min(4,max(0,value.isFinite ? value : 2))); model.setPanoramaTone(tone)
                        }),range: 0...4,step: 0.1,reset: {
                            guard var tone = model.plan?.tone else { return }
                            tone.highlightHeadroom = PanoramaToneSettings.panoramaDefault.highlightHeadroom
                            model.setPanoramaTone(tone)
                        },commit: {}).accessibilityIdentifier("panorama-hdr-brightness")
                        Button(L10n.tr("panorama.tone.reset")) { model.setPanoramaTone(.panoramaDefault) }
                            .disabled(model.plan?.tone == .panoramaDefault).accessibilityIdentifier("reset-panorama-brightness")
                    }
                    Text(L10n.tr("panorama.tone.hint"))
                        .font(.caption2).foregroundStyle(.secondary)
                }.padding(12).background(.thinMaterial).disabled(model.busy)
                    .tourTarget("panorama.tone",in: guide)
            }
        }
    }
    private func toneBinding(_ path: WritableKeyPath<PanoramaToneSettings,Double>) -> Binding<Double> {
        Binding(get: { (model.plan?.tone ?? .panoramaDefault)[keyPath: path] },set: { value in
            var tone = model.plan?.tone ?? .panoramaDefault
            tone[keyPath: path] = min(4,max(-4,value.isFinite ? value : 0)); model.setPanoramaTone(tone)
        })
    }
    private var controls: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let coverage = model.plan?.coverage {
                    PanoramaCoverageControls(coverage, crop: Binding(get: { model.cropUncovered }, set: model.setPanoramaCrop))
                }
                if mode == .shift {
                VStack(alignment: .leading,spacing: 12) {
                Text(L10n.tr("ipad.1d5e10d2cfa8")).font(.headline)
                MobileCameraBodyPicker(selection:$bodyType)
                PanoramaBodyOrientationPicker(cameraBody: bodyType, selection: $orientation)
                Text(bodyType.travel(at: orientation).summary).font(.caption).foregroundStyle(.secondary)
                }.id("panorama.camera").tourTarget("panorama.camera",in: guide)
                VStack(alignment: .leading,spacing: 12) {
                HStack {
                    Text(L10n.tr("ipad.a511909161e1")).font(.caption.weight(.semibold))
                    Spacer()
                    Button(L10n.tr("ipad.0026c5053478"), action: revertLayout).buttonStyle(.bordered)
                        .disabled(appliedLayout == nil || appliedLayout == layout)
                        .accessibilityHint(L10n.tr("ipad.c6c279a60a1f"))
                        .accessibilityIdentifier("revert-panorama-layout")
                }
                Button(L10n.tr("panorama.place.title")) { placing = true }
                    .disabled(model.busy || !validSensor).accessibilityIdentifier("panorama.placement.open")
                if let plan = model.plan { PanoramaPlacementNotice(plan:plan) }
                PanoramaBindingEditor(bindings: $bindings, selection: $bindingSelection)
                if validSensor {
                    MobileDraggablePositions(names: photos.map(\.name), sensor: sensor, travel: bodyType.travel(at: orientation),
                        positions: $positions, selected: $selectedFrame, bindingSelection: $bindingSelection, changed: { index, start, end in
                            var hint = hints[index] ?? .init()
                            hint.recordDrag(from: start, to: end)
                            hints[index] = hint
                            guided = true
                        })
                        .frame(height: 310)
                }
                if !bindingSelection.active {
                    Text(L10n.tr("ipad.e8b944b7ea4c")).font(.caption).foregroundStyle(.secondary)
                }
                }.id("panorama.positions").tourTarget("panorama.positions",in: guide)
                VStack(alignment: .leading,spacing: 12) {
                ForEach(Array(photos.enumerated()), id: \.offset) { i,photo in
                    Button { if bindingSelection.active { bindingSelection.toggle(i) } else { selectedFrame = i } } label: {
                        HStack {
                            if let image = model.thumbnails[photo.id]?.image { MobileThumbnail(image: image,hdr: model.hdr).frame(width: 42, height: 40) }
                            VStack(alignment: .leading) {
                                Text(photo.name).font(.caption.weight(.semibold))
                                let point = positions[i] ?? .zero
                                Text(String(format: L10n.tr("ipad.9126f1282784"), point.x, point.y)).font(.caption.monospacedDigit())
                            }
                            Spacer(); if bindingSelection.active ? bindingSelection.frames.contains(i) : selectedFrame == i { Image(systemName: "checkmark.circle.fill") }
                        }.padding(8).background((bindingSelection.active ? bindingSelection.frames.contains(i) : selectedFrame == i) ? Color.orange.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 8))
                    }.buttonStyle(.plain).accessibilityIdentifier("select-frame-\(i)")
                }
                if !bindingSelection.active && photos.indices.contains(selectedFrame) {
                    Text(L10n.tr("ipad.03ccf7f28574")).font(.caption.weight(.semibold))
                    PanoramaShiftHintEditor(hint: Binding(get: { hints[selectedFrame] ?? .init() }, set: { hint in
                        hints[selectedFrame] = hint == PanoramaShiftHint() ? nil : hint
                        let resolved = hint.resolved(body: bodyType, orientation: orientation, calibration: endStops)
                        let current = positions[selectedFrame] ?? .zero
                        positions[selectedFrame] = CGPoint(x: resolved.x ?? current.x, y: resolved.y ?? current.y)
                        guided = !hints.isEmpty
                    }), suggestion: positions[selectedFrame] ?? .zero, body: bodyType, orientation: orientation, calibration: endStops)
                }
                }.id("panorama.coordinates").tourTarget("panorama.coordinates",in: guide)
                VStack(alignment: .leading,spacing: 12) {
                Toggle(L10n.tr("ipad.1451cd3ff100"), isOn: $guided).accessibilityIdentifier("position-guidance")
                Text(guided ? L10n.tr("panorama.shift.guidance") : L10n.tr("ipad.eb13eb208f76")).font(.caption).foregroundStyle(.secondary)
                }.id("panorama.guidance").tourTarget("panorama.guidance",in: guide)
                } else {
                    VStack(alignment: .leading,spacing: 12) {
                    Text(L10n.tr("ipad.8fc486edfaf6")).font(.headline)
                    if let plan = model.plan { MobilePositionDiagram(plan: plan).frame(height: 280) }
                    Text(L10n.tr("ipad.6bd1217be525")).font(.caption).foregroundStyle(.secondary)
                    }.id("panorama.perspective").tourTarget("panorama.perspective",in: guide)
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text(L10n.tr("ipad.a38fa6d1cdc0")).font(.headline)
                    Toggle(L10n.tr("panorama.deghost.label"),isOn: Binding(get: { options.avoidMotion },set: { enabled in
                        guard options.avoidMotion != enabled else { return }
                        let refreshImmediately = previewStatus == .current
                        options.avoidMotion = enabled
                        if refreshImmediately { model.updatePanoramaOptions(options) }
                    })).toggleStyle(MobileCheckboxStyle()).accessibilityIdentifier("panorama-deghost")
                    Text(L10n.tr("panorama.deghost.hint")).font(.caption).foregroundStyle(.secondary)
                    if mode == .shift {
                    Toggle(L10n.tr("ipad.c44d573e0600"), isOn: $manualSensor).onChange(of: manualSensor) { _,enabled in
                        if !enabled, let known = sources.first?.sensor { sensorWidth = known.width; sensorHeight = known.height }
                    }
                    if manualSensor {
                        DigitalBackMenu { back in
                            let portrait = sources.first.map { $0.size.height > $0.size.width } ?? false
                            sensorWidth = portrait ? back.height : back.width
                            sensorHeight = portrait ? back.width : back.height
                        }
                        LabeledContent(L10n.tr("ipad.66194cc31a4f")) { TextField(L10n.tr("ipad.3019947b6daf"), value: $sensorWidth, format: .number) }
                        LabeledContent(L10n.tr("ipad.c52c57e0197a")) { TextField(L10n.tr("ipad.bfe2eca40179"), value: $sensorHeight, format: .number) }
                    } else { Text(String(format: L10n.tr("ipad.6f62f1f9443a"), sensorWidth, sensorHeight)).font(.caption) }
                    }
                    Toggle(L10n.tr("ipad.884e937d3d20"), isOn: $options.matchExposure)
                    MobileSlider(title: L10n.tr("ipad.11b8fec683fe"), value: $options.seamSoftness,
                                 range: 0...20, reset: { options.seamSoftness = PanoramaOptions().seamSoftness },
                                 commit: {}) // The Update seams button applies these staged options.
                }.accessibilityElement(children: .contain).accessibilityIdentifier("panorama-alignment-options")
                    .id("panorama.alignment").tourTarget("panorama.alignment",in: guide)
                Button(L10n.tr(previewStatus == .needsSeamUpdate ? "panorama.updateSeams" : "ipad.602ad77cd80f"), action: align)
                    .buttonStyle(.borderedProminent)
                    .disabled(model.busy || !validSensor || sources.count < 2).accessibilityIdentifier("align-panorama")
                    .id("panorama.solve").tourTarget("panorama.solve",in: guide)
                Divider()
                VStack(alignment: .leading,spacing: 12) {
                if mode == .shift {
                Text(L10n.tr("ipad.6f427ab8e70e")).font(.caption.weight(.semibold))
                Picker(L10n.tr("5c30b533510f"), selection: $profileID) {
                    Text(L10n.tr("ipad.416c3478ef2c")).tag(UUID?.none)
                    ForEach(model.profiles) { Text($0.name).tag(Optional($0.id)) }
                }
                Toggle(L10n.tr("ipad.2c1f86e2653a"), isOn: $cropToLCC).toggleStyle(MobileCheckboxStyle())
                    .accessibilityIdentifier("panorama-crop-lcc")
                    .disabled(model.plan?.lccState.map { $0.suggestedCropRect == nil && !cropToLCC } ?? false)
                    .onChange(of: cropToLCC) { _,enabled in
                        if model.plan?.lccState != nil && previewStatus == .current { model.setLCCCrop(enabled) }
                    }
                Text(L10n.tr("ipad.70ddfa521391")).font(.caption).foregroundStyle(.secondary)
                Button(L10n.tr("ipad.08b90bbe8907")) {
                    correctWithSelectedProfile()
                }.disabled(model.busy || previewStatus != .current || profileID == nil).accessibilityIdentifier("panorama-lcc")
                if let lcc = model.plan?.lccState { Label(lcc.profileName, systemImage: "checkmark.seal"); Text(String(format: L10n.tr("ipad.0858f5e8bf0a"), lcc.coveredFraction * 100)).font(.caption) }
                if let note = model.lccPositionNote { Text(note).font(.caption).foregroundStyle(.orange) }
                } else { Text(L10n.tr("ipad.panorama.perspectiveLCCNotice")).font(.caption).foregroundStyle(.secondary) }
                }.id("panorama.lcc").tourTarget("panorama.lcc",in: guide)
            }.padding(18).disabled(model.busy)
        }.background(Color(white: 0.105)).accessibilityIdentifier("panorama-controls")
            .tourTarget("panorama.controls",in: guide)
            .onChange(of: guide.step?.id) { _,_ in
                guard let target = guide.step?.target,
                      MobileGuideSteps.panoramaControlTargets.contains(target) else { return }
                proxy.scrollTo(target,anchor: .center)
            }
        }
    }
    private var endStops: LCCEndStopCalibration? {
        model.profiles.first { $0.id == profileID }?.resolvedEndStops
    }
    private var activeHints: [Int: PanoramaShiftPosition] {
        guard mode == .shift, guided else { return [:] }
        return hints.mapValues { $0.resolved(body: bodyType, orientation: orientation, calibration: endStops) }
    }
    private var selectedReference: PanoramaPositionReference? {
        activeHints[selectedFrame]?.point.map { .init(sourceIndex: selectedFrame, positionMM: $0) }
    }
    private func align() {
        guard validSensor, !model.busy else { return }
        if previewStatus == .needsSeamUpdate {
            model.updatePanoramaOptions(options)
            return
        }
        model.error = nil
        model.stitch(options: options, positions: [:], shiftHints: activeHints, axisBindings: bindings,
                     sensor: mode == .shift && manualSensor ? sensor : nil, registrationMode: mode, onAligned: accept)
    }
    private func accept(_ plan: PanoramaPlan) {
        let anchor = selectedReference
        let offset = anchor?.profileOffset(in: plan, sensor: sensor) ?? .zero
        positions = framePositions(plan, offset: offset)
        // Measured absolute reference survives an uncorrected export for later LCC.
        if anchor != nil { model.manifest = PanoramaManifest(plan: plan, offsetMM: offset, sensor: sensor, bodyOrientation: orientation, cameraBody: bodyType) }
        rememberLayout()
    }
    private func rememberLayout() {
        appliedLayout = layout; appliedSelection = selectedFrame; appliedProfileID = profileID
    }
    private func revertLayout() {
        guard let saved = appliedLayout, !model.busy else { return }
        if saved.guided {
            let restored = saved.hints.mapValues { $0.resolved(body: saved.body, orientation: saved.orientation, calibration: endStops) }
            if restored != saved.resolvedHints { profileID = appliedProfileID }
        }
        bindings = saved.bindings
        positions = saved.positions; hints = saved.hints; bodyType = saved.body; orientation = saved.orientation
        sensorWidth = saved.sensorWidth; sensorHeight = saved.sensorHeight; manualSensor = saved.manualSensor
        guided = saved.guided; selectedFrame = appliedSelection
        model.error = nil
        // Pending alignment options still invalidate the preview; Revert only restores the layout.
    }
    private func framePositions(_ plan: PanoramaPlan, offset: CGPoint) -> [Int: CGPoint] {
        Dictionary(uniqueKeysWithValues: plan.sources.indices.map { i in
            let center = plan.relativeShiftCenter(i,sensor:sensor)
            return (i, CGPoint(x:center.x-offset.x,y:center.y-offset.y))
        })
    }
}

struct MobileDraggablePositions: View {
    @Environment(\.locale) private var interfaceLocale
    let names: [String]
    let sensor: SensorSize
    var frameSize: CGSize? = nil
    let travel: PanoramaShiftRange
    @Binding var positions: [Int: CGPoint]
    @Binding var selected: Int
    var bindingSelection: Binding<PanoramaBindingSelection> = .constant(.init())
    var approximatePosition = false
    let changed: (Int, CGPoint, CGPoint) -> Void
    @Namespace private var canvasSpace
    var body: some View {
        let _ = interfaceLocale // Rebuild plain translated strings on live language changes.
        GeometryReader { geometry in
            let footprint=frameSize.map { SensorSize(width:$0.width,height:$0.height,source:"") } ?? sensor
            let bounds = travel.coverage(sensor:sensor,centered:false).union(travel.coverage(sensor:footprint,centered:false)).insetBy(dx:-4,dy:-4)
            let scale = min(geometry.size.width / bounds.width, geometry.size.height / bounds.height)
            let x0 = (geometry.size.width - bounds.width * scale) / 2 - bounds.minX * scale
            let y0 = (geometry.size.height - bounds.height * scale) / 2 - bounds.minY * scale
            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.2)
                let coverage = travel.coverage(sensor: sensor, centered: false)
                Rectangle().stroke(.gray, style: StrokeStyle(lineWidth: 1, dash: [5,4]))
                    .frame(width: coverage.width * scale, height: coverage.height * scale)
                    .offset(x: x0 + coverage.minX * scale, y: y0 + coverage.minY * scale)
                Rectangle().stroke(.white.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [2,3]))
                    .frame(width: sensor.width * scale, height: sensor.height * scale)
                    .offset(x: x0 - sensor.width * scale / 2, y: y0 - sensor.height * scale / 2)
                Image(systemName: "plus").font(.caption).position(x: x0, y: y0)
                ForEach(names.indices, id: \.self) { i in
                    MobileDraggableFrame(name: names[i], index: i, sensor: footprint, travel: travel,
                        position: Binding(get: { positions[i] ?? .zero }, set: { positions[i] = $0 }),
                        selected: $selected, bindingSelection: bindingSelection, scale: scale, zero: CGPoint(x: x0, y: y0),
                        coordinateSpace: canvasSpace, approximatePosition: approximatePosition, changed: changed)
                        .zIndex(selected == i ? 2 : 1)
                }
            }.frame(width: geometry.size.width, height: geometry.size.height)
                .coordinateSpace(name: canvasSpace).clipped().clipShape(RoundedRectangle(cornerRadius: 8))
        }.accessibilityElement(children: .contain).accessibilityIdentifier("body-shift-diagram")
    }
}
/// Keep the stored center fixed during a drag. GestureState resets on completion AND cancellation.
private struct MobileDraggableFrame: View {
    @Environment(\.locale) private var interfaceLocale
    let name: String
    let index: Int
    let sensor: SensorSize
    let travel: PanoramaShiftRange
    @Binding var position: CGPoint
    @Binding var selected: Int
    @Binding var bindingSelection: PanoramaBindingSelection
    let scale: Double
    let zero: CGPoint
    let coordinateSpace: Namespace.ID
    let approximatePosition: Bool
    let changed: (Int, CGPoint, CGPoint) -> Void
    @GestureState private var translation = CGSize.zero

    var body: some View {
        let _ = interfaceLocale // Rebuild plain translated strings on live language changes.
        let center = translation == .zero ? position : travel.dragged(position, translation: translation, pointsPerMM: scale)
        let color = travel.contains(center, tolerance: 0.1) ? [Color.cyan, .purple, .green, .pink][index % 4] : .orange
        let marked = bindingSelection.active ? bindingSelection.frames.contains(index) : selected == index
        Rectangle().fill(color.opacity(marked ? 0.25 : 0.1))
            .overlay(Rectangle().stroke(color, lineWidth: marked ? 2.5 : 1))
            .overlay(Text(name).font(.system(size: 10, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.5).padding(4), alignment: .top)
            .overlay {
                if bindingSelection.active { Text(String(index + 1)).font(.caption.bold()).foregroundStyle(.white) }
                else if selected == index { Image(systemName: "plus").font(.system(size: 11)).foregroundStyle(color).accessibilityHidden(true) }
            }
            .frame(width: sensor.width * scale, height: sensor.height * scale)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named(coordinateSpace))
                .updating($translation) { value, state, transaction in
                    transaction.animation = nil
                    state = value.translation
                }
                .onChanged { _ in selected = index }
                .onEnded { value in
                    let moved = travel.dragged(position, translation: value.translation, pointsPerMM: scale)
                    if moved != position {
                        let start = position
                        position = moved
                        changed(index, start, moved)
                    }
                }, including: bindingSelection.active ? .none : .all)
            .onTapGesture { select() }
            .position(x: zero.x + center.x * scale, y: zero.y - center.y * scale)
            .accessibilityElement(children: .ignore).accessibilityLabel(name)
            .accessibilityAddTraits(.isButton).accessibilityAddTraits(marked ? .isSelected : []).accessibilityAction { select() }
            .accessibilityValue(approximatePosition ? L10n.tr("lcc.position.approximateCenter") :
                String(format: L10n.tr("ipad.95fedff80e4b"), center.x, center.y))
            .accessibilityIdentifier("shift-frame-\(index)")
    }

    private func select() {
        if bindingSelection.active { bindingSelection.toggle(index) } else { selected = index }
    }
}

#endif
