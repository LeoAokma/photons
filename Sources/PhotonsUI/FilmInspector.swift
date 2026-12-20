import SwiftUI
import PhotonsCore
import PhotonsWorkspaceUI
import PhotonsLocalization

extension InspectorView {
    var filmCard: some View {
        let stock = session.edit.film.stock
        let supported = stock?.supportsMTF == true
        return InspectorCardShell(title: Section.film.title,
                                  reset: { selectFilm(nil) },
                                  accessory: { EmptyView() }) {
            filmPicker("film.stock", selection: Binding(
                get: { session.edit.film.stock }, set: { selectFilm($0) })) {
                Text(L10n.tr("film.none")).tag(FilmStock?.none)
                Divider()
                ForEach(FilmStock.allCases, id: \.self) { item in
                    Text(item.displayName).tag(Optional(item))
                }
            }
            .help(stock?.displayName ?? L10n.tr("film.none"))
            sliderRow(L10n.tr("film.exposure"), filmExposure, FilmSettings.exposureRange,
                      "%.2f EV", decimals: 2, enabled: stock != nil,
                      accessibilityID: "inspector.film.exposure",
                      onReset: { resets.field(\.film.exposure, label: L10n.tr("film.exposure")) }) {
                if !$0 { commitFilmExposure() }
            }
            .help(L10n.tr("film.exposure.help"))

            if let stock {
                FilmExposurePlot(stock: stock, exposure: session.edit.film.exposure,
                                 input: session.lastHistogram?.filmInput)
            }

            filmPicker("film.format", selection: filmFormat) {
                ForEach(FilmFormat.allCases, id: \.self) { format in
                    Text("\(format.displayName) · \(format.longEdgeMM.formatted()) mm").tag(format)
                }
            }
            .disabled(stock == nil)
            .help(L10n.tr("film.format.help"))

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) { filmSwitches(supported) }
                VStack(alignment: .leading, spacing: 6) { filmSwitches(supported) }
            }
            if stock != nil && !supported {
                Text(L10n.tr("film.mtf.missing"))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func filmPicker<Value: Hashable, Content: View>(
        _ label: String, selection: Binding<Value>, @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: 6) {
            Text(L10n.tr(label))
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .fixedSize()
            Spacer(minLength: 0)
            Picker(L10n.tr(label), selection: selection, content: content)
                .labelsHidden()
                .controlSize(.mini)
                .pickerStyle(.menu)
                .frame(maxWidth: 186, alignment: .trailing)
                .accessibilityIdentifier("inspector." + label)
        }
    }

    @ViewBuilder
    private func filmSwitches(_ supportsMTF: Bool) -> some View {
        filmToggle("film.mtf", key: \.mtf, enabled: supportsMTF)
        filmToggle("film.grain", key: \.grain, enabled: session.edit.hasFilm)
    }

    private func filmToggle(_ label: String, key: WritableKeyPath<FilmSettings, Bool>,
                            enabled: Bool) -> some View {
        Toggle(L10n.tr(label), isOn: filmSwitch(key, label: label))
            .toggleStyle(.checkbox)
            .controlSize(.mini)
            .font(.system(size: SliderRowStyle.standard.labelSize, weight: .medium))
            .disabled(!enabled)
            .fixedSize()
            .help(L10n.tr(label + ".help"))
            .accessibilityIdentifier("inspector." + label)
    }

    func selectFilm(_ stock: FilmStock?) {
        session.applyEdit { $0.film.stock = stock }
        session.commitEdit(label: Section.film.title, coalesce: false)
    }

    var filmExposure: Binding<Double> {
        Binding(get: { session.edit.film.exposure }, set: { value in
            session.applyEdit { $0.film.exposure = Self.quantized(value, quantum: 0.01) }
        })
    }

    func commitFilmExposure() {
        // Save each release, even if the user has dragged back to the previous value.
        session.commitEdit(label: L10n.tr("film.exposure"), coalesce: false)
    }

    var filmFormat: Binding<FilmFormat> {
        Binding(get: { session.edit.film.format }, set: { value in
            session.applyEdit { $0.film.format = value }
            session.commitEdit(label: L10n.tr("film.format"), coalesce: false)
        })
    }

    func filmSwitch(_ key: WritableKeyPath<FilmSettings, Bool>, label: String) -> Binding<Bool> {
        Binding(get: { session.edit.film[keyPath: key] }, set: { value in
            session.applyEdit { $0.film[keyPath: key] = value }
            session.commitEdit(label: L10n.tr(label), coalesce: false)
        })
    }
}
