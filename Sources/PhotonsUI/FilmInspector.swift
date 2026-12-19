import SwiftUI
import PhotonsCore
import PhotonsLocalization

extension InspectorView {
    var filmCard: some View {
        let stock = session.edit.film.stock
        let supported = stock?.supportsMTF == true
        return InspectorCardShell(title: Section.film.title,
                                  reset: { selectFilm(nil) },
                                  accessory: { EmptyView() }) {
            HStack(spacing: 6) {
                Text(L10n.tr("film.stock"))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                Spacer(minLength: 0)
                Picker(L10n.tr("film.stock"), selection: Binding(
                    get: { session.edit.film.stock }, set: { selectFilm($0) })) {
                    Text(L10n.tr("film.none")).tag(FilmStock?.none)
                    Divider()
                    ForEach(FilmStock.allCases, id: \.self) { item in
                        Text(item.displayName).tag(Optional(item))
                    }
                }
                .labelsHidden()
                .controlSize(.mini)
                .pickerStyle(.menu)
                .frame(maxWidth: 186)
                .help(stock?.displayName ?? L10n.tr("film.none"))
                .accessibilityIdentifier("inspector.film.stock")
            }
            sliderRow(L10n.tr("film.exposure"), filmExposure, FilmSettings.exposureRange,
                      "%.2f EV", decimals: 2, enabled: stock != nil,
                      accessibilityID: "inspector.film.exposure",
                      onReset: { resets.field(\.film.exposure, label: L10n.tr("film.exposure")) }) {
                if !$0 { commitFilmExposure() }
            }
            .help(L10n.tr("film.exposure.help"))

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

    func filmSwitch(_ key: WritableKeyPath<FilmSettings, Bool>, label: String) -> Binding<Bool> {
        Binding(get: { session.edit.film[keyPath: key] }, set: { value in
            session.applyEdit { $0.film[keyPath: key] = value }
            session.commitEdit(label: L10n.tr(label), coalesce: false)
        })
    }
}
