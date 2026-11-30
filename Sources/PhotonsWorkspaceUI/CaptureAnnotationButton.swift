import SwiftUI
import PhotonsCatalog
import PhotonsLocalization
import PhotonsPanorama

public struct CaptureAnnotationButton: View {
    let filename: String
    let load: () async throws -> CaptureAnnotation
    let save: (CaptureAnnotation, CaptureAnnotation) async throws -> Void
    @State private var editing = false

    public init(filename: String, load: @escaping () async throws -> CaptureAnnotation,
                save: @escaping (CaptureAnnotation, CaptureAnnotation) async throws -> Void) {
        self.filename = filename
        self.load = load
        self.save = save
    }

    public var body: some View {
        Button { editing = true } label: {
            Label(L10n.tr("captureAnnotation.title"), systemImage: "square.and.pencil")
        }
        .accessibilityIdentifier("captureAnnotation.open")
        .sheet(isPresented: $editing) {
            CaptureAnnotationSheet(filename: filename, load: load, save: save)
        }
    }
}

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
    var unit: String { self == .shiftX || self == .shiftY ? "mm" : "°" }
}

/// Text stays a draft until Save. An incomplete negative sign must never turn into a cleared reading.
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

    var validated: CaptureAnnotation? {
        var result = record
        for reading in CaptureReading.allCases {
            let entry = (text[reading] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if entry.isEmpty {
                result[keyPath: reading.field] = nil
            } else {
                let number = entry.replacingOccurrences(of: decimalSeparator, with: ".")
                                  .replacingOccurrences(of: "−", with: "-")
                guard let value = Double(number), value.isFinite else { return nil }
                result[keyPath: reading.field] = value
            }
        }
        return result
    }
}

private struct CaptureAnnotationSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    let filename: String
    let load: () async throws -> CaptureAnnotation
    let save: (CaptureAnnotation, CaptureAnnotation) async throws -> Void
    @State private var original: CaptureAnnotation?
    @State private var draft: CaptureAnnotationDraft?
    @State private var equipment = AnnotationEquipment()
    @State private var failure: String?
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.tr("captureAnnotation.title")).font(.headline)
            Text(filename).font(.subheadline).lineLimit(1).truncationMode(.middle)
            if let draft {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        equipmentPicker("body", options: equipment.bodies, id: \.bodyID, name: \.bodyName)
                        equipmentPicker("lens", options: equipment.lenses, id: \.lensID, name: \.lensName)
                        Divider()
                        ForEach(CaptureReading.allCases, id: \.self) { reading in
                            let title = L10n.tr("captureAnnotation." + reading.rawValue)
                            HStack {
                                Text(title)
                                Spacer()
                                TextField(L10n.tr("captureAnnotation.unfilled"), text: Binding(
                                    get: { self.draft?.text[reading] ?? "" },
                                    set: { self.draft?.text[reading] = $0 }))
                                    .accessibilityLabel(title)
                                    .accessibilityIdentifier("captureAnnotation." + reading.rawValue)
                                    .multilineTextAlignment(.trailing)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 96)
                                    #if os(iOS)
                                    .keyboardType(.numbersAndPunctuation)
                                    #endif
                                Text(reading.unit).frame(width: 25, alignment: .leading)
                            }
                        }
                        Text(L10n.tr("captureAnnotation.hint")).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if draft.validated == nil { Text(L10n.tr("captureAnnotation.invalid")).foregroundStyle(.orange) }
                    }.padding(.vertical, 2)
                }
            } else if failure == nil {
                ProgressView()
            }
            if let failure { Text(failure).font(.callout).foregroundStyle(.orange) }
            HStack {
                Button(L10n.tr("2cd0f3be8738")) { dismiss() }
                    .accessibilityIdentifier("captureAnnotation.cancel")
                Spacer()
                Button(L10n.tr("a3434acddb75")) {
                    guard let value = draft?.validated, let original, !saving else { return }
                    saving = true
                    Task { @MainActor in
                        do { try await save(value, original); dismiss() }
                        catch { failure = error.localizedDescription }
                        saving = false
                    }
                }.buttonStyle(.borderedProminent)
                 .disabled(draft?.validated == nil)
                 .accessibilityIdentifier("captureAnnotation.save")
            }
        }
        .padding(20)
        #if os(macOS)
        .frame(width: 430, height: 430)
        #endif
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .task {
            do {
                let record = try await load()
                let options = await Task.detached(priority: .userInitiated) { AnnotationEquipment.read() }.value
                try Task.checkCancellation()
                equipment = options
                failure = options.issue
                original = record
                draft = CaptureAnnotationDraft(record, locale: locale)
            } catch is CancellationError { }
            catch { failure = error.localizedDescription }
        }
    }

    private func equipmentPicker(_ key: String, options: [EquipmentOption],
                                 id: WritableKeyPath<CaptureAnnotation, String?>,
                                 name: WritableKeyPath<CaptureAnnotation, String?>) -> some View {
        let selected = draft?.record[keyPath: id]
        let title = L10n.tr("captureAnnotation." + key)
        return HStack {
            Text(title)
            Spacer()
            Picker(title, selection: Binding<String?>(get: { draft?.record[keyPath: id] }, set: { newID in
                draft?.record[keyPath: id] = newID
                draft?.record[keyPath: name] = options.first { $0.id == newID }?.name
                    ?? (newID == nil ? nil : original?[keyPath: name])
            })) {
                Text(L10n.tr("captureAnnotation.unfilled")).tag(String?.none)
                ForEach(options) { Text($0.name).tag(Optional($0.id)) }
                if let selected, !options.contains(where: { $0.id == selected }) {
                    Text(draft?.record[keyPath: name] ?? selected).tag(Optional(selected))
                }
            }.labelsHidden().pickerStyle(.menu)
             .accessibilityLabel(title).accessibilityIdentifier("captureAnnotation." + key)
        }
    }
}
