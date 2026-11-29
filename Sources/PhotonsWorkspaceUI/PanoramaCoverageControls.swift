import SwiftUI
import PhotonsLocalization
import PhotonsPanorama

public struct PanoramaCoverageControls: View {
    let coverage: PanoramaCoverage
    @Binding var crop: Bool

    public init(_ coverage: PanoramaCoverage, crop: Binding<Bool>) {
        self.coverage = coverage
        _crop = crop
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(L10n.tr("panorama.coverage.missing", coverage.missingFraction.formatted(.percent.precision(.significantDigits(1...2)))),
                  systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            if coverage.editableCrop != nil {
                Toggle(L10n.tr("panorama.coverage.crop"), isOn: $crop)
                    .accessibilityIdentifier("panorama-crop-uncovered")
                Text(L10n.tr("panorama.coverage.help")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
