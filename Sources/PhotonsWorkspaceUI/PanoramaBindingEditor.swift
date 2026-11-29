import SwiftUI
import PhotonsPanorama
import PhotonsLocalization

/// Temporary selection shared by the position diagram, its filename list and the binding buttons.
public struct PanoramaBindingSelection {
    public private(set) var active = false
    public private(set) var frames = Set<Int>()
    public init() {}
    public mutating func toggle(_ index: Int) {
        guard active else { return }
        if !frames.insert(index).inserted { frames.remove(index) }
    }
    mutating func setActive(_ value: Bool) { frames.removeAll(); active = value }
    mutating func clear() { frames.removeAll() }
}

public struct PanoramaBindingEditor: View {
    @Binding var bindings: PanoramaAxisBindings
    @Binding var selection: PanoramaBindingSelection

    public init(bindings: Binding<PanoramaAxisBindings>, selection: Binding<PanoramaBindingSelection>) {
        _bindings = bindings
        _selection = selection
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button { selection.setActive(!selection.active) } label: {
                    Label(L10n.tr(selection.active ? "c0b3fbff51cc" : "panorama.bind.title"),
                          systemImage: selection.active ? "checkmark" : "link")
                }.accessibilityIdentifier("panorama.bind.open")
                if !bindings.isEmpty {
                    Text(L10n.tr("panorama.bind.count", String(bindings.rows.count + bindings.columns.count)))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if selection.active {
                Text(L10n.tr("panorama.bind.instructions")).font(.caption).foregroundStyle(.secondary)
                HStack {
                    ForEach(PanoramaAxisBindings.Axis.allCases, id: \.self) { axis in
                        Button(L10n.tr("panorama.bind." + axis.rawValue)) {
                            bindings.bind(selection.frames, on: axis)
                            selection.clear()
                        }
                        .disabled(selection.frames.count < 2)
                        .accessibilityIdentifier("panorama.bind.add." + axis.rawValue)
                    }
                }
            }
            ForEach(PanoramaAxisBindings.Axis.allCases, id: \.self) { axis in
                ForEach(bindings.groups(on: axis), id: \.self) { group in
                    HStack {
                        Text(L10n.tr("panorama.bind." + axis.rawValue + "Members",
                                     group.map { String($0 + 1) }.joined(separator: ", ")))
                        if selection.active {
                            Button { bindings.remove(group, on: axis) } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.plain)
                                .accessibilityLabel(L10n.tr("panorama.bind.remove"))
                                .accessibilityIdentifier("panorama.bind.remove.\(axis.rawValue).\(group[0])")
                        }
                    }.font(.caption)
                }
            }
        }
    }
}
