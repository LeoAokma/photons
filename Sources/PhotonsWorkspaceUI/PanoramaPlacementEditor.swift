import SwiftUI
import PhotonsPanorama
import PhotonsLocalization

public struct PanoramaPlacementEditor: View {
    let urls: [URL]
    let bindings: PanoramaAxisBindings
    let hints: [Int: PanoramaShiftPosition]
    let sensor: SensorSize?
    let options: PanoramaOptions
    let previous: PanoramaPlan?
    let accepted: (PanoramaPlan) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var session: PanoramaPlacementSession?
    @State private var layout: PanoramaPlacementLayout?
    @State private var undo: [PanoramaPlacementLayout] = []
    @State private var selected = 0
    @State private var drag = CGSize.zero
    @State private var zoom = 1.0
    @State private var snapping = true
    @State private var busy = false
    @State private var notice = ""
    @State private var confirmManual = false
    @State private var token = PanoramaCancellation()

    public init(urls: [URL], bindings: PanoramaAxisBindings, hints: [Int:PanoramaShiftPosition], sensor: SensorSize?,
                options: PanoramaOptions, previous: PanoramaPlan?, accepted: @escaping (PanoramaPlan) -> Void) {
        self.urls = urls; self.bindings = bindings; self.hints = hints; self.sensor = sensor
        self.options = options; self.previous = previous; self.accepted = accepted
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.tr("panorama.place.title")).font(.headline)
                Spacer()
                Button(L10n.tr("3fd47edce45b")) { token.cancel(); dismiss() }
            }
            if let session, let layout {
                Text(L10n.tr("panorama.place.instructions")).font(.callout)
                GeometryReader { proxy in
                    ScrollView([.horizontal,.vertical]) {
                        canvas(session,layout,size:CGSize(width:max(1,proxy.size.width)*zoom,height:max(1,proxy.size.height)*zoom))
                    }.background(Color.black.opacity(0.88))
                }
                HStack {
                    Toggle(L10n.tr("panorama.place.snap"),isOn:$snapping)
                    Spacer()
                    Button { zoom = max(1,zoom/1.5) } label: { Image(systemName:"minus.magnifyingglass") }.disabled(zoom <= 1)
                    Button { zoom = min(4,zoom*1.5) } label: { Image(systemName:"plus.magnifyingglass") }.disabled(zoom >= 4)
                    Button(L10n.tr("panorama.place.undo")) {
                        if let last = undo.popLast() { self.layout = last; notice = "" }
                    }.disabled(undo.isEmpty || busy).accessibilityIdentifier("panorama.placement.undo")
                }
                if layout.pieces.count > 1 {
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(layout.pieces, id: \.self) { group in
                                Button(memberLabel(group)) { selected = group[0] }
                                    .font(.caption).foregroundStyle(group.contains(selected) ? Color.accentColor : .primary)
                                    .accessibilityIdentifier("panorama.placement.group.\(group[0])")
                            }
                        }
                    }
                }
                ForEach(Array(layout.narrowSeams.enumerated()), id: \.offset) { _, seam in
                    Text(Self.seamLabel(seam)).font(.caption).foregroundStyle(.orange)
                }
                if !notice.isEmpty { Text(notice).font(.caption).accessibilityIdentifier("panorama.placement.status") }
                HStack {
                    if busy { ProgressView().controlSize(.small) }
                    Spacer()
                    Button(L10n.tr("panorama.place.apply")) {
                        if layout.needsManualReview { confirmManual = true } else { apply(session,layout,manual:false) }
                    }.disabled(busy).buttonStyle(.borderedProminent).accessibilityIdentifier("panorama.placement.apply")
                }
            } else {
                Spacer()
                HStack { Spacer(); if notice.isEmpty { ProgressView(L10n.tr("panorama.place.loading")) } else { Text(notice) }; Spacer() }
                Spacer()
            }
        }.padding(16)
        #if os(macOS)
        .frame(minWidth: 620, idealWidth: 840, minHeight: 450, idealHeight: 630)
        #endif
        .task {
            do {
                let cancellation = token, urls = urls, bindings = bindings, hints = hints, sensor = sensor, options = options, previous = previous
                let result = try await Task.detached(priority:.userInitiated) {
                    try PanoramaPlacementSession(urls:urls,bindings:bindings,hints:hints,sensor:sensor,options:options,
                                                 previous:previous,cancellation:cancellation)
                }.value
                try cancellation.check()
                session = result; layout = result.initial
            } catch { if !Task.isCancelled { notice = error.localizedDescription } }
        }
        .onDisappear { token.cancel() }
        .alert(L10n.tr("panorama.place.manualReview"),isPresented:$confirmManual) {
            Button(L10n.tr("panorama.place.useManual")) { if let session, let layout { apply(session,layout,manual:true) } }
            Button(L10n.tr("2cd0f3be8738"),role:.cancel) {}
        }
    }

    private func memberLabel(_ group: [Int]) -> String { group.map { "#\($0+1)" }.joined(separator:", ") }

    public static func seamLabel(_ seam: PanoramaNarrowSeam) -> String {
        L10n.tr("panorama.place.seam", seam.first.map { String($0+1) }.joined(separator:", "),
                seam.second.map { String($0+1) }.joined(separator:", "), String(format:"%.1f",100*seam.overlapFraction))
    }

    private func canvas(_ session: PanoramaPlacementSession, _ layout: PanoramaPlacementLayout, size: CGSize) -> some View {
        let rects = zip(layout.origins,session.sizes).map { CGRect(origin:$0.0,size:$0.1) }
        let bounds = rects.reduce(CGRect.null) { $0.union($1) }
        let scale = max(0.00001,min((size.width-30)/max(bounds.width,1),(size.height-26)/max(bounds.height,1)))
        let group = layout.pieces.first { $0.contains(selected) } ?? []
        let dx = (size.width-bounds.width*scale)/2, dy = (size.height-bounds.height*scale)/2
        return ZStack(alignment:.topLeading) {
            Color.clear
            ForEach(rects.indices,id: \.self) { i in
                let r = rects[i], active = group.contains(i)
                Image(decorative:session.thumbnails[i],scale:1)
                    .resizable().interpolation(.medium)
                    .frame(width:r.width*scale,height:r.height*scale)
                    .overlay(alignment:.topLeading) {
                        Text("#\(i+1)").font(.caption2.bold()).padding(3).foregroundStyle(.white).background(.black.opacity(0.7))
                    }
                    .overlay(Rectangle().stroke(active ? Color.accentColor : Color.white.opacity(0.20),lineWidth:active ? 1.5 : 0.5))
                    .contentShape(Rectangle())
                    .highPriorityGesture(DragGesture(minimumDistance:2,coordinateSpace:.named("panorama.placement.canvas"))
                        .onChanged { value in
                            guard !busy else { return }
                            selected = i; drag = value.translation
                        }.onEnded { value in
                            guard !busy else { return }
                            drag = .zero
                            drop(session,layout,member:i,delta:CGSize(width:value.translation.width/scale,height:value.translation.height/scale),radius:28/scale)
                        })
                    .onTapGesture { selected = i }
                    .accessibilityElement(children:.ignore).accessibilityAddTraits(.isImage)
                    .accessibilityLabel(urls[i].lastPathComponent)
                    .accessibilityIdentifier("panorama.placement.frame.\(i)")
                    .offset(x:dx+(r.minX-bounds.minX)*scale+(active ? drag.width : 0),
                            y:dy+(r.minY-bounds.minY)*scale+(active ? drag.height : 0))
                    .zIndex(active ? 1 : 0)
            }
        }.frame(width:size.width,height:size.height,alignment:.topLeading)
            .coordinateSpace(name:"panorama.placement.canvas").clipped()
    }

    private func drop(_ session: PanoramaPlacementSession,_ original: PanoramaPlacementLayout,member: Int,delta: CGSize,radius: Double) {
        guard delta != .zero else { return }
        undo.append(original)
        var moved = original
        moved.move(member:member,by:delta); layout = moved
        guard snapping, moved.pieces.count > 1 else { notice = L10n.tr("panorama.place.moved"); return }
        let request = moved, token = token
        busy = true; notice = L10n.tr("panorama.place.search")
        Task {
            defer { busy = false }
            do {
                let match = try await Task.detached(priority:.userInitiated) {
                    try session.snap(request,moving:member,radius:radius,cancellation:token)
                }.value
                try token.check()
                if let match { layout = match; notice = L10n.tr("panorama.place.joined") }
                else { notice = L10n.tr("panorama.place.noMatch") }
            } catch { notice = error.localizedDescription }
        }
    }

    private func apply(_ session: PanoramaPlacementSession,_ layout: PanoramaPlacementLayout,manual: Bool) {
        busy = true; notice = L10n.tr("panorama.place.applying")
        let token = token
        Task {
            defer { busy = false }
            do {
                let plan = try await Task.detached(priority:.userInitiated) {
                    try session.apply(layout,acceptManual:manual,cancellation:token)
                }.value
                try token.check()
                accepted(plan); dismiss()
            } catch { notice = error.localizedDescription }
        }
    }
}

public struct PanoramaPlacementNotice: View {
    let plan: PanoramaPlan
    public init(plan: PanoramaPlan) { self.plan = plan }
    public var body: some View {
        if plan.manuallyPlaced { Text(L10n.tr("panorama.place.manualReview")).font(.caption).foregroundStyle(.orange) }
        ForEach(Array(plan.lowConfidenceSeams.enumerated()),id:\.offset) { _, seam in
            Text(PanoramaPlacementEditor.seamLabel(seam)).font(.caption).foregroundStyle(.orange)
        }
    }
}
