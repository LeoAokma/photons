import SwiftUI
import PhotonsCatalog
import PhotonsLocalization
import PhotonsPanorama

private struct EquipmentOption: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
}

private struct AnnotationEquipment: Sendable {
    var bodies: [EquipmentOption] = []
    var lenses: [EquipmentOption] = []

    var issue: String?

    static func read() -> Self {
        let store = LCCProfileStore()
        var issues: [String] = []
        do { try store.installBundledProfile() }
        catch { issues.append(error.localizedDescription) }
        let bodies = CameraBodyStore().catalog()
        let lenses = store.catalog()
        issues += bodies.issues + lenses.issues
        return Self(bodies: bodies.bodies.map { .init(id: $0.id, name: $0.name) },
                    lenses: lenses.profiles.map { .init(id: $0.id.uuidString, name: $0.name) },
                    issue: issues.first)
    }
}

enum CaptureReading: String, CaseIterable {
    case shiftX, shiftY, tilt, swing

    var field: WritableKeyPath<CaptureAnnotation, Double?> {
        switch self {
        case .shiftX: return \.shiftXMM
        case .shiftY: return \.shiftYMM
        case .tilt: return \.tiltDegrees
        case .swing: return \.swingDegrees
        }
    }
    var isShift: Bool { self == .shiftX || self == .shiftY }
    var unit: String { isShift ? "mm" : "°" }
}

/// Keep in-progress text separate from the last committed reading.
struct CaptureAnnotationDraft {
    var record: CaptureAnnotation
    var text: [CaptureReading: String] = [:]
    let decimalSeparator: String

    init(_ record: CaptureAnnotation, locale: Locale) {
        self.record = record
        decimalSeparator = locale.decimalSeparator ?? "."
        for reading in CaptureReading.allCases {
            if let value = record[keyPath: reading.field] {
                text[reading] = String(value).replacingOccurrences(of: ".", with: decimalSeparator)
            }
        }
    }

    /// Blank clears one axis. A partial or invalid number preserves the last stored value.
    func applying(_ reading: CaptureReading, to saved: CaptureAnnotation) -> CaptureAnnotation? {
        var result = saved
        let entry = (text[reading] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if entry.isEmpty {
            result[keyPath: reading.field] = nil
        } else {
            let number = entry.replacingOccurrences(of: decimalSeparator, with: ".")
                .replacingOccurrences(of: "−", with: "-")
            guard let value = Double(number), value.isFinite else { return nil }
            result[keyPath: reading.field] = value
        }
        if reading == .shiftX && saved.shiftXMM != result.shiftXMM { result.shiftXSolved=nil }
        if reading == .shiftY && saved.shiftYMM != result.shiftYMM { result.shiftYSolved=nil }
        return result
    }
}

public struct CaptureAnnotationEditor: View {
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var focused: CaptureReading?
    @State private var catalog: Catalog?
    @State private var draft: CaptureAnnotationDraft?
    @State private var equipment = AnnotationEquipment()
    @State private var failure: String?

    private let assetIDs: [String]
    @State private var panoramaIDs: Set<String> = []
    @State private var records: [CaptureAnnotation] = []
    @State private var dirty: Set<CaptureReading> = []
    private let mixedID = "__mixed_capture_equipment__"
    private let openCatalog: () async throws -> Catalog

    public init(assetID: String, catalog: @escaping () async throws -> Catalog) {
        self.init(assetIDs:[assetID],catalog:catalog)
    }

    public init(assetIDs:[String], catalog:@escaping () async throws -> Catalog) {
        self.assetIDs = assetIDs
        self.openCatalog = catalog
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(assetIDs.count > 1 ? L10n.tr("captureAnnotation.batch",String(assetIDs.count)) : L10n.tr("captureAnnotation.title"))
                .font(.caption.weight(.semibold)).accessibilityIdentifier("captureAnnotation.title")
            if let draft {
                equipmentPicker("body", options: equipment.bodies, id: \.bodyID, name: \.bodyName)
                equipmentPicker("lens", options: equipment.lenses, id: \.lensID, name: \.lensName)
                HStack(spacing: 10) { field(.shiftX); field(.shiftY) }
                    .disabled(!records.isEmpty && panoramaIDs.count == records.count)
                if !panoramaIDs.isEmpty {
                    Text(panoramaIDs.count == records.count ? L10n.tr("captureAnnotation.panorama")
                         : L10n.tr("captureAnnotation.mixedPanorama",String(records.count-panoramaIDs.count)))
                        .font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("captureAnnotation.panorama")
                }
                HStack(spacing: 10) { field(.tilt); field(.swing) }
                if CaptureReading.allCases.contains(where: { draft.applying($0, to: draft.record) == nil }) {
                    Text(L10n.tr("captureAnnotation.invalid")).font(.caption).foregroundStyle(.orange)
                }
            } else if failure == nil {
                ProgressView().controlSize(.small)
            }
            if let failure {
                Text(failure).font(.caption).foregroundStyle(.orange)
                Button(L10n.tr("captureAnnotation.reload")) { Task { await load() } }
            }
            if let issue = equipment.issue { Text(issue).font(.caption).foregroundStyle(.orange) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .help(L10n.tr("captureAnnotation.hint"))
        .onReceive(NotificationCenter.default.publisher(for:.solvedCapturePositionsSaved)) { note in
            guard let ids=note.object as? Set<String>,!ids.isDisjoint(with:assetIDs),focused == nil else {return}
            Task { await load() }
        }
        .onChange(of: focused) { previous, _ in
            if let previous { commit([previous]) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { commit(CaptureReading.allCases) }
        }
        .onDisappear { commit(CaptureReading.allCases) }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            commit(CaptureReading.allCases)
        }
        #endif
        .task {
            await load()
            guard !Task.isCancelled else { return }
            let options = await Task.detached(priority: .utility) { AnnotationEquipment.read() }.value
            if !Task.isCancelled { equipment = options }
        }
    }

    @MainActor private func load() async {
        do {
            let db = try await openCatalog()
            try Task.checkCancellation()
            panoramaIDs = try db.panoramaIDs(in:assetIDs)
            records = try db.captureAnnotations(for:assetIDs)
            dirty.removeAll()
            catalog = db
            rebuildDraft()
            failure = nil
        } catch is CancellationError { }
        catch { failure = error.localizedDescription }
    }

    private func eligible(_ reading:CaptureReading) -> [CaptureAnnotation] {
        reading.isShift ? records.filter { !panoramaIDs.contains($0.assetID) } : records
    }
    private func mixed(_ reading:CaptureReading) -> Bool {
        let values = eligible(reading).map { $0[keyPath:reading.field] }
        return Set(values).count > 1
    }

    private func rebuildDraft() {
        guard let first=records.first else { draft=nil; return }
        var updated=CaptureAnnotationDraft(first,locale:locale)
        for reading in CaptureReading.allCases {
            if dirty.contains(reading) {updated.text[reading]=draft?.text[reading]}
            else if mixed(reading) {updated.text[reading]=nil}
            else if reading.isShift && !panoramaIDs.isEmpty {
                updated.text[reading]=eligible(reading).first.flatMap { CaptureAnnotationDraft($0,locale:locale).text[reading] }
            }
        }
        draft=updated
    }

    private func persist(_ updated:[CaptureAnnotation], finished:Set<CaptureReading> = []) {
        guard let catalog,updated.count == records.count else {return}
        let changes=zip(records,updated).compactMap { original,value in
            original == value ? nil : CaptureAnnotationChange(original:original,value:value)
        }
        do {
            if !changes.isEmpty {try catalog.saveCaptureAnnotations(changes)}
            records=updated
            dirty.subtract(finished)
            rebuildDraft()
            failure=nil
        } catch { failure=error.localizedDescription }
    }

    private func commit(_ readings:[CaptureReading]) {
        guard let draft else {return}
        let edited=dirty.intersection(readings).filter {draft.applying($0,to:draft.record) != nil}
        guard !edited.isEmpty else {return}
        persist(records.map { record in
            edited.reduce(record) { value,reading in
                if reading.isShift && panoramaIDs.contains(record.assetID) {return value}
                return draft.applying(reading,to:value) ?? value
            }
        },finished:Set(edited))
    }

    private func field(_ reading: CaptureReading) -> some View {
        let title = L10n.tr("captureAnnotation." + reading.rawValue) + " (" + reading.unit + ")"
        return VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(spacing:2) {
            TextField(L10n.tr(mixed(reading) ? "captureAnnotation.mixed" : "captureAnnotation.unfilled"), text: Binding(
                get: { draft?.text[reading] ?? "" }, set: { draft?.text[reading] = $0;dirty.insert(reading) }))
                .accessibilityLabel(title)
                .accessibilityIdentifier("captureAnnotation." + reading.rawValue)
                .textFieldStyle(.roundedBorder)
                .focused($focused, equals: reading)
                .onSubmit { commit([reading]) }
                #if os(iOS)
                .keyboardType(.numbersAndPunctuation)
                #endif
                if mixed(reading) {
                    Button {draft?.text[reading]="";dirty.insert(reading);commit([reading])} label: {Image(systemName:"xmark.circle")}
                        .buttonStyle(.plain).accessibilityLabel(L10n.tr("captureAnnotation.clear",title))
                }
            }
        }.frame(maxWidth: .infinity)
    }

    private func equipmentPicker(_ key: String, options: [EquipmentOption],
                                 id: WritableKeyPath<CaptureAnnotation, String?>,
                                 name: WritableKeyPath<CaptureAnnotation, String?>) -> some View {
        let mixed = Set(records.map {$0[keyPath:id]}).count > 1
        let selected = mixed ? mixedID : records.first?[keyPath:id]
        let title = L10n.tr("captureAnnotation." + key)
        return HStack(spacing: 4) {
            Text(title).font(.caption).fixedSize()
            Spacer(minLength: 2)
            Picker(title, selection: Binding<String?>(get: { selected }, set: { newID in
                guard newID != mixedID, newID != selected else {return}
                let chosenName=options.first { $0.id == newID }?.name
                persist(records.map { original in
                    var value=original
                    value[keyPath:id]=newID
                    value[keyPath:name]=chosenName
                    return value
                })
            })) {
                if mixed {Text(L10n.tr("captureAnnotation.mixed")).tag(Optional(mixedID))}
                Text(L10n.tr("captureAnnotation.unfilled")).tag(String?.none)
                ForEach(options) { Text($0.name).tag(Optional($0.id)) }
                if let selected, !mixed, !options.contains(where: { $0.id == selected }) {
                    Text(draft?.record[keyPath: name] ?? selected).tag(Optional(selected))
                }
            }
            .labelsHidden().pickerStyle(.menu).lineLimit(1)
            .accessibilityLabel(title).accessibilityIdentifier("captureAnnotation." + key)
        }
    }
}
