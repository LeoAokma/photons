import SwiftUI
import PhotonsLocalization

/// Page two has three successive frame placements, all on the same pair of maps.
struct LCCCreationWalkthrough {
    var page = 1
    var revealed = 0
    mutating func next() {
        if page == 2 && revealed < 3 { revealed += 1 }
        else if page < 3 { page += 1 }
    }
    mutating func back() {
        if page == 2 && revealed > 0 { revealed -= 1 }
        else if page > 1 { page -= 1 }
    }
}

public struct LCCCreationTutorial: View {
    private let dismiss: () -> Void
    @State private var progress = LCCCreationWalkthrough()
    @State private var example: LCCCreationExample?
    @State private var loadFailed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    public init(dismiss: @escaping () -> Void) { self.dismiss = dismiss }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("60XL + 2i  ·  CFV 100C").font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(progress.page) / 3").monospacedDigit().foregroundStyle(.secondary)
                Button(L10n.tr("lcc.create.guide.skip"), action: dismiss)
                    .keyboardShortcut(.cancelAction).accessibilityIdentifier("creation-guide-skip")
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L10n.tr("lcc.create.guide.title\(progress.page)")).font(.title2.bold())
                        .accessibilityAddTraits(.isHeader).accessibilityIdentifier("creation-guide-page-\(progress.page)")
                    Text(L10n.tr("lcc.create.guide.body\(progress.page)")).fixedSize(horizontal:false, vertical:true)
                    if let example {
                        if progress.page == 1 { matrix(example) }
                        else {
                            maps(example)
                            if progress.page == 2 { sampleStrip(example) }
                            else {
                                Text(L10n.tr("lcc.create.guide.size", String(example.plates.count),
                                             String(format:"%.2f MB", Double(example.bytes) / 1_000_000)))
                                    .font(.callout.weight(.medium))
                            }
                        }
                    } else if loadFailed {
                        Text(L10n.tr("lcc.create.guide.unavailable")).foregroundStyle(.secondary)
                    } else {
                        ProgressView().frame(maxWidth:.infinity, minHeight:180)
                    }
                }.frame(maxWidth:.infinity, alignment:.leading)
            }
            Divider()
            HStack {
                if progress.page > 1 {
                    Button(L10n.tr("lcc.create.guide.back")) { navigate(forward:false) }
                        .accessibilityIdentifier("creation-guide-back")
                }
                Spacer()
                Button(L10n.tr(progress.page == 3 ? "lcc.create.guide.finish" : "lcc.create.guide.next")) {
                    if progress.page == 3 { dismiss() } else { navigate(forward:true) }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("creation-guide-next")
            }
        }
        .padding(22)
        .task {
            do { example = try await LCCCreationExample.bundled.value }
            catch { loadFailed = true }
        }
    }

    private func navigate(forward: Bool) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration:0.18)) {
            if forward { progress.next() } else { progress.back() }
        }
    }

    private func matrix(_ e: LCCCreationExample) -> some View {
        Grid(horizontalSpacing:8, verticalSpacing:5) {
            GridRow {
                Text("Y / X").foregroundStyle(.secondary)
                ForEach(e.xs, id:\.self) { x in Text(String(format:"%+.0f mm",x)) }
            }
            ForEach(e.ys, id:\.self) { y in
                GridRow {
                    Text(String(format:"%+.0f mm",y))
                    ForEach(e.xs, id:\.self) { x in
                        if let plate = e.plates.first(where:{ $0.position == CGPoint(x:x,y:y) }) {
                            Image(decorative:plate.image,scale:1).resizable().aspectRatio(contentMode:.fit)
                                .frame(maxWidth:110,maxHeight:70)
                                .accessibilityElement(children:.ignore).accessibilityLabel(plate.reading)
                        }
                    }
                }
            }
        }.font(.caption.monospacedDigit()).frame(maxWidth:.infinity)
    }

    private let frameColors: [Color] = [.yellow, .cyan, .orange]

    private func sampleStrip(_ e: LCCCreationExample) -> some View {
        HStack(alignment:.top, spacing:10) {
            ForEach(Array(e.examples.enumerated()), id:\.element.id) { index, plate in
                VStack(spacing:3) {
                    Image(decorative:plate.image,scale:1).resizable().aspectRatio(contentMode:.fit)
                        .frame(height:42).overlay {
                            if index < progress.revealed { Rectangle().strokeBorder(frameColors[index],lineWidth:2) }
                        }
                    Text(L10n.tr("lcc.create.guide.sample\(index)")).font(.caption.bold())
                    Text(plate.reading).font(.caption2.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
                }.frame(maxWidth:.infinity)
            }
        }
    }

    private func maps(_ e: LCCCreationExample) -> some View {
        let all = progress.page == 3
        let frames = all ? e.plates : Array(e.examples.prefix(progress.revealed))
        return HStack(alignment:.top, spacing:14) {
            map(e, image:e.falloff, frames:frames, all:all, key:"falloff")
            map(e, image:e.redShift, frames:frames, all:all, key:"red")
        }.frame(maxWidth:.infinity)
    }

    private func map(_ e: LCCCreationExample, image: CGImage, frames: [LCCCreationExample.Plate],
                     all: Bool, key: String) -> some View {
        VStack(spacing:4) {
            Text(L10n.tr("lcc.create.guide."+key)).font(.subheadline.bold())
            Image(decorative:image,scale:1).resizable().aspectRatio(contentMode:.fit)
                .background(.secondary.opacity(0.12))
                .overlay {
                    Canvas { context, size in
                        for (index, plate) in frames.enumerated() {
                            let rect = e.displayRect(plate, size:size)
                            let path = Path(rect.insetBy(dx:0.8,dy:0.8))
                            context.stroke(path,with:.color(.black.opacity(0.8)),lineWidth:all ? 2 : 3)
                            context.stroke(path,with:.color(all ? .white.opacity(0.82) : frameColors[index]),lineWidth:all ? 0.8 : 1.7)
                        }
                        if !all {
                            for plate in frames {
                                let rect = e.displayRect(plate, size:size)
                                let point = CGPoint(x:rect.midX,y:rect.midY)
                                let label = Text(String(format:"%+.0f, %+.0f",plate.position.x,plate.position.y))
                                    .font(.caption2.bold().monospacedDigit()).foregroundStyle(.white)
                                let resolved = context.resolve(label)
                                let extent = resolved.measure(in:size)
                                let box = CGRect(x:point.x-extent.width/2-3,y:point.y-extent.height/2-1,
                                                 width:extent.width+6,height:extent.height+2)
                                context.fill(Path(roundedRect:box,cornerRadius:3),with:.color(.black.opacity(0.8)))
                                context.draw(resolved,at:point)
                            }
                        }
                    }
                }.frame(maxWidth:.infinity, maxHeight:all ? 280 : 212)
            Text(L10n.tr("lcc.create.guide."+key+".scale")).font(.caption2).foregroundStyle(.secondary)
        }.frame(maxWidth:.infinity)
        .accessibilityElement(children:.ignore)
        .accessibilityLabel(L10n.tr("lcc.create.guide."+key))
        .accessibilityValue(L10n.tr("lcc.create.guide.frames", String(frames.count)))
        .accessibilityIdentifier("creation-guide-map-"+key)
    }
}
