#if os(iOS)
import SwiftUI
import PhotonsCore
import PhotonsExport
import PhotonsFileAccess
import PhotonsLocalization
import PhotonsWorkspaceUI
import UniformTypeIdentifiers

/// Each entry captures its own crop and border. Format changes cannot alter the layout.
private struct SliceBatch: Identifiable {
    struct Entry {
        let source: MobileSliceSource
        let settings: SliceSettings
        let layout: SliceLayout
    }
    let id = UUID()
    let entries: [Entry]
    var count: Int { entries.reduce(0) { $0 + $1.layout.count } }
    var tile: ImageSize {
        let layout = entries[0].layout
        return ImageSize(width: layout.tileWidth, height: layout.tileHeight)
    }

    func jobs(preset: ExportPreset, parent: URL) throws -> [MobileSliceJob] {
        let validated = try preset.validated()
        var destinations = Set<String>()
        return try entries.map { entry in
            let url = SocialMediaSliceExporter.outputDirectory(source: entry.source.photo.url, parent: parent)
            guard destinations.insert(url.standardizedFileURL.path.lowercased()).inserted else {
                throw SliceError.invalid("slices.error.duplicate")
            }
            var settings = entry.settings
            settings.exportPreset = validated
            return MobileSliceJob(source: entry.source, settings: settings, layout: entry.layout,
                                  destination: url, replace: FileManager.default.fileExists(atPath: url.path))
        }
    }
}

struct MobileSlicesView: View {
    @ObservedObject var model: MobileWorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @State private var sources: [MobileSliceSource] = []
    @State private var index = 0
    @State private var preview: CGImage?
    @State private var settings = SliceSettings()
    @State private var fills: [String: Double] = [:]
    @State private var guides = true
    @State private var batch: SliceBatch?
    @State private var output = SliceOutputOptions()
    @State private var previewHDR = true
    @State private var notice: String?
    @State private var failure: String?

    private var current: MobileSliceSource? { sources.indices.contains(index) ? sources[index] : nil }
    private var longEdge: Int { max(settings.width, settings.height) }
    private var landscape: Bool { settings.width > settings.height }

    private func configure(edge: Int, horizontal: Bool) {
        settings.width = horizontal ? edge : edge * 3 / 4
        settings.height = horizontal ? edge * 3 / 4 : edge
    }

    private func limit(_ source: MobileSliceSource) -> Double {
        (try? SliceLayout.maximumFill(size: source.size, settings: settings)) ?? 98
    }

    private func entry(_ source: MobileSliceSource) throws -> SliceBatch.Entry {
        var value = settings
        value.fill = min(fills[source.id] ?? value.fill, limit(source))
        return try .init(source: source, settings: value, layout: SliceLayout.plan(size: source.size, settings: value))
    }

    private func open(_ selected: [MobileSliceSource]) {
        guard !selected.isEmpty else { return }
        do { batch = SliceBatch(entries: try selected.map(entry)) }
        catch { failure = error.localizedDescription }
    }

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                if let current {
                    if proxy.size.width >= 850 && proxy.size.height >= 440 {
                        HStack(spacing: 0) {
                            previewColumn(current)
                            Divider()
                            controls(current).frame(width: 330)
                        }
                    } else {
                        ScrollView {
                            previewColumn(current).frame(height: min(500, max(330, proxy.size.width * 0.65)))
                            controls(current, scrolling: false)
                        }
                    }
                } else if failure == nil {
                    ProgressView(L10n.tr("slices.loading")).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView(L10n.tr("slices.noPreview"), systemImage: "photo",
                                           description: Text(failure ?? ""))
                }
            }
            .navigationTitle(L10n.tr("slices.title")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("3fd47edce45b")) { dismiss() }.accessibilityIdentifier("slices-close")
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    if let failure, current != nil { Text(failure).foregroundStyle(.orange).font(.caption) }
                    if let notice { Text(notice).font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("slices-completed") }
                    ViewThatFits(in: .horizontal) {
                        HStack { exportButtons }.fixedSize(horizontal: true, vertical: false)
                        VStack { exportButtons }
                    }
                }
                .padding(12).frame(maxWidth: .infinity).background(.bar)
            }
        }
        .task {
            do {
                let result = try await model.engine.sliceSources(model.slicePhotos, activeID: model.active?.id, activeEdit: model.edit)
                guard !result.isEmpty else { throw MobileError.message(L10n.tr("slices.noPreview")) }
                if let active = result.firstIndex(where: { $0.id == model.active?.id }) { index = active }
                sources = result
            } catch { failure = error.localizedDescription }
        }
        .task(id: (current?.id ?? "") + (previewHDR ? ":hdr" : ":sdr")) {
            guard let current else { return }
            preview = nil
            failure = nil
            do {
                let frame = try await model.engine.frame(current.photo, edit: current.edit, hdr: previewHDR)
                try Task.checkCancellation()
                preview = frame.image
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
        .sheet(item: $batch, onDismiss: { previewHDR = output.encoding.hdr }) { selected in
            SliceExportSheet(model: model, batch: selected, initial: output, previewHDR: $previewHDR) { options in
                output = options
                notice = L10n.tr("slices.completed", String(selected.entries.count)) + " · " + options.parentName
            }
            .preferredColorScheme(.dark).tint(.orange)
        }
    }

    @ViewBuilder private var exportButtons: some View {
        if sources.count > 1, let current {
            Button(L10n.tr("slices.exportCurrent")) { open([current]) }.buttonStyle(.bordered)
        }
        Button(L10n.tr("slices.exportSelection", String(sources.count))) { open(sources) }
            .buttonStyle(.borderedProminent).disabled(sources.isEmpty)
            .accessibilityIdentifier("slices-export-selection")
    }

    private func previewColumn(_ source: MobileSliceSource) -> some View {
        VStack(spacing: 12) {
            HStack {
                Button { index -= 1 } label: { Image(systemName: "chevron.left").frame(width: 38, height: 36) }
                    .disabled(index == 0).accessibilityLabel(L10n.tr("slices.previous"))
                Text(source.photo.name).lineLimit(1).truncationMode(.middle).font(.headline)
                Spacer()
                Text("\(index + 1) / \(sources.count)").monospacedDigit()
                Button { index += 1 } label: { Image(systemName: "chevron.right").frame(width: 38, height: 36) }
                    .disabled(index + 1 == sources.count).accessibilityLabel(L10n.tr("slices.next"))
            }
            if let preview, let layout = try? entry(source).layout {
                GeometryReader { bounds in
                    let scale = min(bounds.size.width / CGFloat(layout.canvasWidth),
                                    bounds.size.height / CGFloat(layout.tileHeight))
                    canvas(preview, layout: layout, scale: scale)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                HStack {
                    Text(L10n.tr("slices.strip", String(layout.count))).font(.headline)
                    Spacer()
                    Toggle(L10n.tr("slices.guides"), isOn: $guides).fixedSize().font(.subheadline)
                }
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 12) {
                        ForEach(0..<layout.count, id: \.self) { number in
                            VStack(spacing: 4) {
                                canvas(preview, layout: layout, scale: 108 / CGFloat(layout.tileHeight), tile: number)
                                Text(String(format: "%03d", number + 1)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                }.frame(height: 134)
            } else if failure != nil || (try? entry(source)) == nil {
                Text(failure ?? L10n.tr("slices.error.tooLarge")).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.padding(.horizontal, 16).padding(.vertical, 8)
    }

    private func canvas(_ image: CGImage, layout: SliceLayout, scale: CGFloat, tile: Int? = nil) -> some View {
        let width = CGFloat(tile == nil ? layout.canvasWidth : layout.tileWidth) * scale
        return Color.white.frame(width: width, height: CGFloat(layout.tileHeight) * scale)
            .overlay(alignment: .topLeading) {
                Image(decorative: image, scale: 1).resizable()
                    .allowedDynamicRange(previewHDR ? .high : .standard)
                    .frame(width: CGFloat(layout.photoWidth) * scale, height: CGFloat(layout.photoHeight) * scale)
                    .offset(x: CGFloat(layout.x - (tile ?? 0) * layout.tileWidth) * scale, y: CGFloat(layout.y) * scale)
            }
            .overlay(alignment: .leading) {
                if tile == nil && guides {
                    ForEach(1..<layout.count, id: \.self) { i in
                        Rectangle().fill(.black.opacity(0.45)).frame(width: 1).offset(x: CGFloat(i * layout.tileWidth) * scale)
                    }
                }
            }.clipped()
    }

    @ViewBuilder private func controls(_ source: MobileSliceSource, scrolling: Bool = true) -> some View {
        let maxFill = limit(source)
        let fill = Binding<Double>(get: { min(fills[source.id] ?? settings.fill, maxFill) },
                                   set: { fills[source.id] = min(maxFill, $0) })
        let parameters = VStack(alignment: .leading, spacing: 16) {
            Text(L10n.tr("slices.parameters")).font(.headline)
            Picker(L10n.tr("slices.orientation"), selection: Binding(get: { landscape }, set: { configure(edge: longEdge, horizontal: $0) })) {
                Text(L10n.tr("slices.portrait")).tag(false)
                Text(L10n.tr("slices.landscape")).tag(true)
            }.pickerStyle(.segmented)
            Text(L10n.tr("slices.resolution")).font(.subheadline)
            Picker(L10n.tr("slices.resolution"), selection: Binding(get: { longEdge }, set: { configure(edge: $0, horizontal: landscape) })) {
                ForEach(SliceSettings.resolutions, id: \.self) { edge in
                    Text(verbatim: landscape ? "\(edge) × \(edge * 3 / 4)" : "\(edge * 3 / 4) × \(edge)").tag(edge)
                }
            }.labelsHidden().pickerStyle(.menu).accessibilityIdentifier("slices-size")
            Text(L10n.tr("slices.resampling")).font(.subheadline)
            Picker(L10n.tr("slices.resampling"), selection: $settings.resampling) {
                ForEach(SliceResampling.allCases, id: \.self) { Text($0.title).tag($0) }
            }.labelsHidden().pickerStyle(.menu)
            Divider()
            Text(L10n.tr("slices.currentFrame")).font(.headline)
            LabeledContent(L10n.tr("slices.fill"), value: String(format: "%.1f%%", fill.wrappedValue))
            Slider(value: fill, in: 10...max(10.1, maxFill), step: 0.1).accessibilityLabel(L10n.tr("slices.fill"))
            Text(L10n.tr("slices.fillLimit", String(format: "%.1f", maxFill))).font(.caption).foregroundStyle(.secondary)
        }.padding(20)
        if scrolling { ScrollView { parameters } } else { parameters }
    }
}

struct SliceOutputOptions {
    var encoding = MobileExportSettings(format: "jpeg", longEdge: 0, quality: 0.95)
    var parent: FileAccess?
    var color: OutputPrimaries = .sRGB
    var metadata: ExportMetadataLevel = .none
    var watermark = ""
    var hdrKinds: [ExportFormat: HDRKind] = [:]
    var depths: [ExportFormat: Int] = [:]
    var parentName: String {
        parent?.url.lastPathComponent ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Photons") + " → Exports"
    }
    var format: ExportFormat { encoding.preset.format }
    // ImageIO on iPad can advertise a writable container yet reject the ISO auxiliary
    // image at finalization. Use Core Image's Apple map for JPEG/HEIC and curves for AVIF.
    var availableKinds: [HDRKind] {
        format.hdrKinds.filter { $0.isHDR && !(format == .avif && $0 == .gainMap) }
    }
    var kind: HDRKind {
        guard encoding.hdr else { return .none }
        if let kind = hdrKinds[format], availableKinds.contains(kind) { return kind }
        return format == .avif ? .pq : format.defaultHDRKind
    }
    var preset: ExportPreset {
        var value = encoding.preset
        value.hdrKind = kind
        if kind == .gainMap { value.hdr?.gainMap = .apple }
        value.hdr?.halfSize = false
        if format != .tiff, let depth = depths[format] { value.bitDepth = depth }
        value.bitDepth = value.effectiveBitDepth
        value.colorSpace = color
        value.sdrToneMapping = .standard
        value.metadataLevel = metadata
        value.watermarkText = watermark
        return value
    }
}

private struct SliceExportSheet: View {
    @ObservedObject var model: MobileWorkspaceModel
    let batch: SliceBatch
    @Binding var previewHDR: Bool
    let saved: (SliceOutputOptions) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var options: SliceOutputOptions
    @State private var picking = false
    @State private var failure: String?
    @State private var pending: [MobileSliceJob] = []
    @State private var replacing = false
    @StateObject private var authorization = PhotoExportAuthorization()

    init(model: MobileWorkspaceModel, batch: SliceBatch, initial: SliceOutputOptions,
         previewHDR: Binding<Bool>, saved: @escaping (SliceOutputOptions) -> Void) {
        self.model = model
        self.batch = batch
        _previewHDR = previewHDR
        self.saved = saved
        _options = State(initialValue: initial)
    }

    private var example: String {
        let source = batch.entries[0].source.photo.url
        let folder = SocialMediaSliceExporter.outputDirectory(source: source).lastPathComponent
        return folder + "/" + SocialMediaSliceExporter.fileName(source: source, number: 1, format: options.format)
    }

    private func prepareExport() {
        failure = nil
        do {
            let parent = options.parent?.url ?? model.engine.libraryURL.deletingLastPathComponent().appendingPathComponent("Exports", isDirectory: true)
            let jobs = try batch.jobs(preset: options.preset, parent: parent)
            if jobs.contains(where: \.replace) {
                pending = jobs
                replacing = true
            } else { start(jobs) }
        } catch { failure = error.localizedDescription }
    }

    private func start(_ jobs: [MobileSliceJob]) {
        model.exportSlices(jobs, parent: options.parent, onFailure: { failure = $0 }) {
            saved(options)
            dismiss()
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    MobileExportEncoding(settings: $options.encoding, size: batch.tile, slices: true)
                } header: {
                    Text(L10n.tr("slices.exportSummary", String(batch.entries.count), String(batch.count),
                                 String(batch.tile.width), String(batch.tile.height))).textCase(nil)
                }.disabled(model.busy)
                Section {
                    Button { picking = true } label: {
                        LabeledContent(L10n.tr("slices.parentFolder")) {
                            Label(options.parentName, systemImage: "folder").lineLimit(1).truncationMode(.middle)
                        }
                    }.accessibilityIdentifier("slices-parent")
                    if options.parent != nil {
                        Button(L10n.tr("slices.resetParent")) { options.parent = nil; failure = nil }
                    }
                    Text(verbatim: example).font(.footnote.monospaced()).accessibilityIdentifier("slices-example")
                } footer: { Text(L10n.tr("slices.subfolderHint")) }
                .disabled(model.busy)
                Section {
                    colorControls
                    DisclosureGroup(L10n.tr("aa9f217c8186")) {
                        TextField(L10n.tr("454aca5e7137"), text: $options.watermark)
                    }
                }.disabled(model.busy)
            }
            .safeAreaInset(edge: .bottom) { footer }
            .disabled(authorization.busy)
            .navigationTitle(L10n.tr("slices.exportTitle")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("slices.cancel")) { dismiss() }
                        .disabled(model.busy || authorization.busy).accessibilityIdentifier("slices-options-cancel")
                }
            }
        }
        .exportSubscriptions(authorization)
        .interactiveDismissDisabled(model.busy || authorization.busy)
        .onChange(of: options.encoding.hdr) { _, hdr in previewHDR = hdr }
        .onChange(of: options.preset) { _, _ in failure = nil }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            do { options.parent = FileAccess(try result.get()); failure = nil }
            catch { failure = error.localizedDescription }
        }
        .alert(L10n.tr("slices.replace.title"), isPresented: $replacing) {
            Button(L10n.tr("slices.replace"), role: .destructive) { start(pending) }
            Button(L10n.tr("slices.cancel"), role: .cancel) { pending = [] }
        } message: { Text(L10n.tr("slices.replace.detail", String(pending.filter(\.replace).count))) }
    }

    private var footer: some View {
        VStack(spacing: 8) {
            if let failure { Text(failure).foregroundStyle(.orange).font(.footnote).accessibilityIdentifier("export-error") }
            HStack(spacing: 16) {
                if model.busy {
                    ProgressView(value: model.progress) { Text(model.status).lineLimit(1).truncationMode(.middle) }
                    Button(L10n.tr("slices.cancel")) { model.cancel() }.buttonStyle(.bordered)
                } else {
                    let estimate = ExportFileSizeEstimator.estimate(
                        contents: Array(repeating: batch.tile, count: batch.count), preset: options.preset, linearDNG: false)
                    Text(ExportFileSizeText.summary(estimate)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.tr("76420433f22d")) {
                        authorization.request(.slices, proceed: prepareExport)
                    }.accessibilityIdentifier("confirm-export").buttonStyle(.borderedProminent)
                }
            }
        }.padding(.horizontal, 20).padding(.vertical, 12).background(.bar)
    }

    @ViewBuilder private var colorControls: some View {
        let format = options.format
        let kinds = options.availableKinds
        if options.encoding.hdr && kinds.count > 1 {
            Picker(L10n.tr("c39de769f2a9"), selection: Binding(get: { options.kind }, set: { options.hdrKinds[format] = $0 })) {
                ForEach(kinds, id: \.self) { Text($0.displayName).tag($0) }
            }
        }
        let depths = format.bitDepths(for: options.kind)
        if format != .tiff && depths.count > 1 {
            Picker(L10n.tr("09220325fb3e"), selection: Binding(get: { options.preset.bitDepth }, set: { options.depths[format] = $0 })) {
                ForEach(depths, id: \.self) { Text(L10n.tr("60dcc1d0f458", String($0))).tag($0) }
            }
        }
        Picker(L10n.tr("3c663ac9fe3f"), selection: $options.color) {
            ForEach(OutputPrimaries.allCases, id: \.self) { Text($0.displayName).tag($0) }
        }
        Picker(L10n.tr("aeae1c799c94"), selection: $options.metadata) {
            ForEach(ExportMetadataLevel.allCases, id: \.self) { Text($0.displayName).tag($0) }
        }
    }
}
#endif
