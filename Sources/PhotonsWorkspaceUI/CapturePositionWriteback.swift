import SwiftUI
import PhotonsCatalog
import PhotonsPanorama
import PhotonsLocalization

extension Notification.Name {
    static let solvedCapturePositionsSaved = Self("Photons.SolvedCapturePositionsSaved")
}

public struct CapturePositionWriteback: Identifiable {
    public let id = UUID()
    let catalog: Catalog
    struct Row: Identifiable {
        var id: String { change.value.assetID }
        let position: CGPoint
        let filename: String
        let change: CaptureAnnotationChange
    }
    let rows: [Row]
    var overwriteCount: Int { rows.filter { $0.change.original.shiftReading != nil }.count }

    public init?(library: CapturePositionLibrary?, positions: [(URL,CGPoint)]) throws {
        guard let library else {return nil}
        var rows: [Row] = [], seen=Set<String>()
        for (url,p) in positions {
            guard p.x.isFinite,p.y.isFinite, let original=try library.annotation(url,requireSingleExposure:true),seen.insert(original.assetID).inserted else {continue}
            var value=original
            if value.shiftXMM != p.x { value.shiftXMM=p.x;value.shiftXSolved=true }
            if value.shiftYMM != p.y { value.shiftYMM=p.y;value.shiftYSolved=true }
            rows.append(.init(position:p,filename:url.lastPathComponent,change:.init(original:original,value:value)))
        }
        guard !rows.isEmpty else {return nil}
        catalog=library.catalog;self.rows=rows
    }

    /// A composite has no single camera shift. Older manifests identify its original frames
    /// by sibling filenames. Only an unambiguous original in this library can receive a reading.
    public static func positions(plan: PanoramaPlan, manifest: PanoramaManifest, standalone: Bool) -> [(URL,CGPoint)] {
        guard manifest.registrationMode != .perspective, manifest.weightedOffsets == nil,
              plan.lccState?.weightedOffsets == nil, let offset=manifest.profileOffsetMM else {return []}
        if standalone, let url=plan.sources.first?.url, manifest.frames.count == 1 {
            return manifest.pictureCenter(offset:offset).map { [(url,$0)] } ?? []
        }
        return manifest.frames.indices.compactMap { i in
            guard let point=manifest.position(of:i,offset:offset) else {return nil}
            if standalone {
                let name=manifest.frames[i].filename
                guard (name as NSString).lastPathComponent == name, name != ".", name != "..", !name.isEmpty,
                      let parent=plan.sources.first?.url.deletingLastPathComponent() else {return nil}
                return (parent.appendingPathComponent(name),point)
            }
            guard plan.sources.indices.contains(i) else {return nil}
            return (plan.sources[i].url,point)
        }
    }

    public func save() throws {
        try catalog.saveCaptureAnnotations(rows.map(\.change))
        NotificationCenter.default.post(name:.solvedCapturePositionsSaved,object:Set(rows.map(\.id)))
    }
}

public struct CapturePositionWritebackView: View {
    let proposal: CapturePositionWriteback
    let finish: (Bool) -> Void
    @State private var help=false
    @State private var error: String?
    public init(proposal: CapturePositionWriteback, finish: @escaping (Bool)->Void) {
        self.proposal=proposal;self.finish=finish
    }
    public var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text(L10n.tr(proposal.overwriteCount > 0 ? "lcc.store.overwrite" : "lcc.store.title")).font(.headline)
                Spacer()
                Button {help.toggle()} label:{Image(systemName:"questionmark.circle")}
                    .accessibilityLabel(L10n.tr("lcc.store.helpTitle")).accessibilityIdentifier("lcc.store.help")
            }
            Text(L10n.tr("lcc.store.count",String(proposal.rows.count),String(proposal.overwriteCount)))
            if help {Text(L10n.tr("lcc.store.help")).font(.callout).fixedSize(horizontal:false,vertical:true)}
            ScrollView {
                VStack(alignment:.leading,spacing:5) {
                    ForEach(proposal.rows) { row in
                        HStack {
                            Text(row.filename).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(String(format:"X %+.2f  Y %+.2f mm",row.position.x,row.position.y)).monospacedDigit()
                        }
                    }
                }
            }.frame(maxHeight:140)
            if let error {Text(error).foregroundStyle(.orange)}
            HStack {
                Button(L10n.tr("2cd0f3be8738")) {finish(false)}
                Spacer()
                Button(L10n.tr("lcc.store.skip")) {finish(true)}.accessibilityIdentifier("lcc.store.skip")
                Button(L10n.tr(proposal.overwriteCount > 0 ? "lcc.store.replace" : "a3434acddb75")) {
                    do {try proposal.save();finish(true)} catch {self.error=error.localizedDescription}
                }.buttonStyle(.borderedProminent).accessibilityIdentifier("lcc.store.save")
            }
        }.padding(20)
    }
}
