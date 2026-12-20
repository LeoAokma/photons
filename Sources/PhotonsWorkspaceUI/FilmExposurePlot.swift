import SwiftUI
import PhotonsCore
import PhotonsLocalization

/// Film-relative EV, independent of the main histogram's SDR white point.
public struct FilmExposurePlot: View {
    private let guide: FilmLatitude
    private let counts: [Int]
    private let compact: Bool
    @State private var showInfo = false
    @Environment(\.locale) private var locale

    public init(stock: FilmStock, exposure: Double, input: FilmExposureHistogram?, compact: Bool = false) {
        self.compact = compact
        guide = stock.latitude
        counts = input?.bins(exposure: exposure) ?? []
    }

    private var reference: String {
        let source = L10n.tr(guide.source == .measured ? "film.plot.field" : "film.plot.estimate")
        let low = guide.stops.lowerBound.formatted(.number.precision(.fractionLength(0...1)).locale(locale))
        let high = guide.stops.upperBound.formatted(.number.precision(.fractionLength(0...1)).locale(locale))
        return "\(source)  \(low) … +\(high) EV" + (guide.openHighlights ? " →" : "")
    }

    private var explanation: String {
        L10n.tr("film.plot.help") + (guide.openHighlights ? "\n\n" + L10n.tr("film.plot.negative") : "")
    }

    public var body: some View {
        let title = L10n.tr("film.plot.title")
        let empty = !counts.contains { $0 > 0 }
        VStack(spacing: 3) {
            HStack(spacing: 4) {
                Button { showInfo.toggle() } label: {
                    HStack(spacing: 4) {
                        Text(title).fontWeight(.medium)
                        Image(systemName: "info.circle").padding(.vertical, 2)
                    }
                    #if os(iOS)
                    .frame(minHeight: compact ? 26 : 36)
                    #endif
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("film.plot.info"))
                .popover(isPresented: $showInfo) {
                    Text(explanation).font(.callout).lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: 236, alignment: .leading).padding()
                        .presentationCompactAdaptation(.popover)
                }
                Spacer(minLength: 0)
                Text(reference).monospacedDigit()
            }
            #if os(iOS)
            .font(.caption)
            #else
            .font(.system(size: 10))
            #endif
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(.secondary)
            Canvas { context, size in
                draw(&context, size: size)
            }
            .frame(height: compact ? 52 : 72)
            .background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: 4))
            .overlay {
                if empty {
                    Text(L10n.tr("film.plot.empty")).font(.caption2)
                        .foregroundStyle(.white.opacity(0.8)).padding(.horizontal, 5)
                        .background(Color(white: 0.09)).offset(y: -6)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("film.exposure.histogram")
            .accessibilityLabel(title)
            .accessibilityValue(empty ? reference + ", " + L10n.tr("film.plot.empty") : reference)
            .accessibilityHint(explanation)
        }
        .help(explanation)
    }

    private func draw(_ context: inout GraphicsContext, size: CGSize) {
        let plot = CGRect(x: 9, y: 5, width: max(1, size.width - 18), height: size.height - 22)
        let axis = FilmExposureHistogram.range
        func x(_ ev: Double) -> CGFloat {
            plot.minX + (ev - axis.lowerBound) / (axis.upperBound - axis.lowerBound) * plot.width
        }
        let left = x(guide.stops.lowerBound), right = x(guide.stops.upperBound)
        let amber = Color(red: 0.97, green: 0.73, blue: 0.38)
        let band = CGRect(x: left, y: plot.minY, width: right - left, height: plot.height)
        context.fill(Path(band), with: .color(amber.opacity(0.13)))
        for step in Int(axis.lowerBound)...Int(axis.upperBound) {
            let px = x(Double(step))
            let major = step.isMultiple(of: 2)
            var tick = Path()
            tick.move(to: CGPoint(x: px, y: plot.minY))
            tick.addLine(to: CGPoint(x: px, y: plot.maxY + (major ? 2 : 0)))
            context.stroke(tick, with: .color(.white.opacity(major ? 0.17 : 0.08)), lineWidth: 0.7)
            if major {
                let label = step > 0 ? "+\(step)" : "\(step)"
                let text = Text(verbatim: label).font(.system(size: 9, weight: step == 0 ? .bold : .regular))
                    .foregroundColor(step == 0 ? .white : .white.opacity(0.72))
                context.draw(text, at: CGPoint(x: px, y: plot.maxY + 9))
            }
        }

        // As in the main histogram, a black or overflow spike cannot shrink the interior.
        let interior = counts.dropFirst().dropLast().max() ?? 0
        let peak = interior > 0 ? interior : (counts.max() ?? 0)
        if peak > 0 {
            var area = Path()
            area.move(to: CGPoint(x: plot.minX, y: plot.maxY))
            let width = plot.width / CGFloat(counts.count)
            for (index, n) in counts.enumerated() {
                let height = (plot.height - 3) * min(1, CGFloat(n) / CGFloat(peak))
                let px = plot.minX + CGFloat(index) * width
                area.addLine(to: CGPoint(x: px, y: plot.maxY - height))
                area.addLine(to: CGPoint(x: px + width, y: plot.maxY - height))
            }
            area.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY))
            area.closeSubpath()
            context.fill(area, with: .color(Color(white: 0.82)))
        }

        var zero = Path()
        zero.move(to: CGPoint(x: x(0), y: plot.minY))
        zero.addLine(to: CGPoint(x: x(0), y: plot.maxY))
        context.stroke(zero, with: .color(.white), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))

        var window = Path()
        window.move(to: CGPoint(x: left, y: plot.maxY))
        window.addLine(to: CGPoint(x: left, y: plot.minY))
        window.addLine(to: CGPoint(x: right, y: plot.minY))
        if guide.openHighlights {
            window.addLine(to: CGPoint(x: right + 5, y: plot.minY))
            window.addLines([CGPoint(x: right + 2, y: plot.minY - 3),
                             CGPoint(x: right + 5, y: plot.minY),
                             CGPoint(x: right + 2, y: plot.minY + 3)])
        } else {
            window.addLine(to: CGPoint(x: right, y: plot.maxY))
        }
        context.stroke(window, with: .color(amber), lineWidth: 1.2)
    }
}
