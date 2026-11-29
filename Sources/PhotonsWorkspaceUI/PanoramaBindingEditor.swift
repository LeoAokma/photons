import SwiftUI
import PhotonsPanorama
import PhotonsLocalization

public struct PanoramaBindingEditor: View {
    @Binding var bindings: PanoramaAxisBindings
    let names: [String]
    @State private var showing = false

    public init(bindings: Binding<PanoramaAxisBindings>, names: [String]) {
        _bindings = bindings
        self.names = names
    }

    public var body: some View {
        HStack {
            Button { showing = true } label: {
                Label(L10n.tr("panorama.bind.title"), systemImage: "link")
            }.accessibilityIdentifier("panorama.bind.open")
            if !bindings.isEmpty {
                Text(L10n.tr("panorama.bind.count", String(bindings.rows.count + bindings.columns.count)))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: $showing) {
            BindingSheet(names: names, original: bindings) { bindings = $0 }
        }
    }
}

private struct BindingSheet: View {
    let names: [String]
    let save: (PanoramaAxisBindings) -> Void
    @State private var draft: PanoramaAxisBindings
    @State private var selection = Set<Int>()
    @Environment(\.dismiss) private var dismiss

    init(names: [String], original: PanoramaAxisBindings, save: @escaping (PanoramaAxisBindings) -> Void) {
        self.names = names
        self.save = save
        _draft = State(initialValue: original)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.tr("panorama.bind.title")).font(.title2.bold())
            Text(L10n.tr("panorama.bind.instructions")).font(.callout).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), alignment: .leading)], alignment: .leading) {
                        ForEach(names.indices, id: \.self) { index in
                            Button {
                                if !selection.insert(index).inserted { selection.remove(index) }
                            } label: {
                                HStack {
                                    Image(systemName: selection.contains(index) ? "checkmark.square.fill" : "square")
                                    Text("\(index + 1) · \(names[index])").lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 0)
                                }.contentShape(Rectangle()).padding(.vertical, 3)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selection.contains(index) ? .isSelected : [])
                            .accessibilityIdentifier("panorama.bind.frame.\(index)")
                        }
                    }
                    HStack {
                        ForEach(PanoramaAxisBindings.Axis.allCases, id: \.self) { axis in
                            Button(L10n.tr("panorama.bind." + axis.rawValue)) {
                                draft.bind(selection, on: axis)
                                selection.removeAll()
                            }.disabled(selection.count < 2)
                                .accessibilityIdentifier("panorama.bind.add." + axis.rawValue)
                        }
                    }
                    ForEach(PanoramaAxisBindings.Axis.allCases, id: \.self) { axis in
                        ForEach(draft.groups(on: axis), id: \.self) { group in
                            HStack {
                                Text(L10n.tr("panorama.bind." + axis.rawValue + "Members",
                                             group.map { String($0 + 1) }.joined(separator: ", ")))
                                Spacer()
                                Button { draft.remove(group, on: axis) } label: {
                                    Image(systemName: "minus.circle")
                                }
                                .accessibilityLabel(L10n.tr("panorama.bind.remove"))
                                .accessibilityIdentifier("panorama.bind.remove.\(axis.rawValue).\(group[0])")
                            }
                        }
                    }
                }.padding(2)
            }
            HStack {
                Spacer()
                Button(L10n.tr("2cd0f3be8738")) { dismiss() }.keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("panorama.bind.cancel")
                Button(L10n.tr("panorama.bind.apply")) { save(draft); dismiss() }
                    .keyboardShortcut(.defaultAction).accessibilityIdentifier("panorama.bind.apply")
            }
        }
        .padding(22)
        #if os(macOS)
        .frame(width: 500, height: 420)
        #endif
    }
}
