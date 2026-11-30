import SwiftUI
import PhotonsLocalization

public struct LCCPreviewComparison: View {
    @Binding private var showingOriginal: Bool

    public init(showingOriginal: Binding<Bool>) { _showingOriginal = showingOriginal }

    public var body: some View {
        Picker(L10n.tr("lcc.preview.calculate"), selection: $showingOriginal) {
            Text(L10n.tr("lcc.preview.original")).tag(true)
            Text(L10n.tr("lcc.preview.corrected")).tag(false)
        }.pickerStyle(.segmented).accessibilityIdentifier("lcc.preview.comparison")
    }
}
