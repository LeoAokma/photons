import SwiftUI
import PhotonsLocalization
import PhotonsPanorama

public struct LCCSensorFormatPicker: View {
    @Binding var format: LCCSensorFormat
    let recorded: SensorSize?
    public init(format: Binding<LCCSensorFormat>, recorded: SensorSize? = nil) {
        _format = format; self.recorded = recorded
    }
    public var body: some View {
        Picker(L10n.tr("a4f7cbe44e92"),selection:$format.choice) {
            Text(L10n.tr("97f973377efe")).tag(LCCSensorFormat.Choice.automatic)
            Text(verbatim:"44 × 33 · 43.8 × 32.9 mm").tag(LCCSensorFormat.Choice.medium44)
            Text(verbatim:"54 × 40 mm").tag(LCCSensorFormat.Choice.medium54)
            Text(verbatim:"135 · 36 × 24 mm").tag(LCCSensorFormat.Choice.fullFrame)
            Text(L10n.tr("8a2e28474a49")).tag(LCCSensorFormat.Choice.custom)
        }.accessibilityIdentifier("lcc.sensor.format")
        if format.choice == .custom {
            HStack {
                TextField(L10n.tr("345ff469e07d"),value:$format.width,format:.number)
                    .accessibilityIdentifier("lcc.sensor.width")
                Text("×")
                TextField(L10n.tr("b8da5e89518e"),value:$format.height,format:.number)
                    .accessibilityIdentifier("lcc.sensor.height")
                Text("mm")
            }.textFieldStyle(.roundedBorder)
        } else if format.choice == .automatic, let recorded {
            Text(String(format:"%.2f × %.2f mm",recorded.width,recorded.height)).font(.caption).foregroundStyle(.secondary)
        }
        if !format.valid { Text(L10n.tr("0edf8c27def3")).font(.caption).foregroundStyle(.orange) }
    }
}
