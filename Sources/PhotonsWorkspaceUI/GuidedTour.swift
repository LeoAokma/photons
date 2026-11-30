import SwiftUI
import PhotonsLocalization

public struct TourStep: Identifiable {
    public let id: String
    public let target: String
    let fallback: String?
    var title: String { L10n.tr("guide.\(id).title") }
    var detail: String { L10n.tr("guide.\(id).body") }
    public init(_ id: String, target: String? = nil, fallback: String? = nil) {
        self.id = id; self.target = target ?? id; self.fallback = fallback
    }
}

@MainActor
public final class GuidedTour: ObservableObject {
    public init() {}
    private var continuation: (() -> Void)?
    public var canContinue: Bool { continuation != nil && index + 1 == steps.count }
    public func finishAndContinue() {
        guard canContinue else { return }
        let action=continuation
        close()
        action?()
    }
    @Published public private(set) var steps: [TourStep] = []
    @Published public private(set) var index = 0
    @Published public private(set) var frames: [String: CGRect] = [:]
    private var completion: (() -> Void)?
    public var active: Bool { !steps.isEmpty }
    public var step: TourStep? { steps.indices.contains(index) ? steps[index] : nil }
    public func start(_ steps: [TourStep], then continuation: (() -> Void)? = nil, completion: (() -> Void)? = nil) {
        self.continuation = continuation; self.completion = completion; index = 0; self.steps = steps
    }
    public func next() { if index + 1 < steps.count { index += 1 } }
    public func previous() { if index > 0 { index -= 1 } }
    public func swipe(translation: CGSize) {
        // Ignore taps, small drags and vertical reading scrolls. One gesture changes one page.
        guard abs(translation.width) >= 44, abs(translation.width) > abs(translation.height) * 1.4 else { return }
        if translation.width < 0 { next() } else { previous() }
    }
    public func close() {
        let finished = completion
        continuation = nil; completion = nil; steps = []; index = 0
        finished?()
    }
    public func register(_ id: String, frame: CGRect) {
        guard frame.width.isFinite, frame.height.isFinite, frame.origin.x.isFinite, frame.origin.y.isFinite,
              frames[id] != frame else { return }
        frames[id] = frame
    }
    public func remove(_ id: String) { if frames[id] != nil { frames.removeValue(forKey: id) } }
    public func highlight(in viewport: CGRect) -> CGRect? {
        guard let step else { return nil }
        for id in [step.target,step.fallback].compactMap({ $0 }) {
            guard let frame = frames[id] else { continue }
            let visible = frame.intersection(viewport)
            if !visible.isNull, visible.width > 2, visible.height > 2 {
                return visible.offsetBy(dx: -viewport.minX,dy: -viewport.minY)
            }
        }
        return nil
    }
}

/// Prefer space outside the highlighted control; clamp to the viewport on small windows.
public enum TourLayout {
    public static func cardArea(target: CGRect?, safe: CGRect) -> CGRect {
        guard let target else { return safe }
        let gap: CGFloat = 12
        let regions = [
            CGRect(x: safe.minX,y: safe.minY,width: max(0,target.minX-safe.minX-gap),height: safe.height),
            CGRect(x: max(safe.minX,target.maxX+gap),y: safe.minY,width: max(0,safe.maxX-target.maxX-gap),height: safe.height),
            CGRect(x: safe.minX,y: safe.minY,width: safe.width,height: max(0,target.minY-safe.minY-gap)),
            CGRect(x: safe.minX,y: max(safe.minY,target.maxY+gap),width: safe.width,height: max(0,safe.maxY-target.maxY-gap))
        ].map { $0.intersection(safe) }.filter {
            !$0.isNull && $0.width >= min(260,safe.width) && $0.height >= min(230,safe.height)
        }
        return regions.max { $0.width * $0.height < $1.width * $1.height } ?? safe
    }
}

private struct TourTarget: ViewModifier {
    let id: String
    @Environment(\.guidedTour) var guide
    func body(content: Content) -> some View { content.tourTarget(id,in:guide) }
}

extension EnvironmentValues {
    @Entry var guidedTour: GuidedTour? = nil
}

private struct TourScroller: ViewModifier {
    @ObservedObject var tour: GuidedTour
    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content.onChange(of:tour.step?.target,initial:true) { _,id in
                if let id { proxy.scrollTo(id,anchor:.center) }
            }
        }
    }
}

private struct OptionalTourScroller: ViewModifier {
    @Environment(\.guidedTour) private var tour
    @ViewBuilder func body(content: Content) -> some View {
        if let tour { content.modifier(TourScroller(tour:tour)) } else {content}
    }
}

public extension View {
    func scrollToTourSteps() -> some View { modifier(OptionalTourScroller()) }
    func tourTarget(_ id: String) -> some View { modifier(TourTarget(id:id)) }

    @ViewBuilder
    func tourTarget(_ id: String, in guide: GuidedTour?) -> some View {
        if let guide { tourTarget(id,in: guide) } else { self }
    }
    func tourTarget(_ id: String, in guide: GuidedTour) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { guide.register(id,frame: $0) }
            .onDisappear { guide.remove(id) }
    }
    func tourOverlay(_ guide: GuidedTour) -> some View {
        // Reserve a separate footer so Close never covers the real panorama Export button.
        // Padding also constrains NavigationStack's hosted content. An outer
        // safeAreaInset alone can leave its bottom export row behind the guide footer.
        environment(\.guidedTour,guide)
        .padding(.bottom,guide.active ? 64 : 0)
        #if os(macOS)
        .disabled(guide.active) // Also suspend shortcuts on controls behind the guide.
        #endif
        .allowsHitTesting(!guide.active)
        .accessibilityHidden(guide.active)
        .overlay { if guide.active { TourOverlay(guide: guide).ignoresSafeArea() } }
    }
}

public struct TourButton: View {
    public init(action: @escaping () -> Void) { self.action=action }
    @Environment(\.locale) private var interfaceLocale
    let action: () -> Void
    public var body: some View {
        let _ = interfaceLocale // Rebuild plain translated strings on live language changes.
        Button(action: action) {
            Text("💡").font(.system(size: 20)).frame(width: 32,height: 32)
                .background(Color(white: 0.18),in: Circle())
                .overlay(Circle().stroke(.white.opacity(0.3),lineWidth: 1))
                .frame(width: 44,height: 44)
        }.buttonStyle(.plain).accessibilityLabel(L10n.tr("guide.title"))
    }
}

private struct TourOverlay: View {
    @Environment(\.locale) private var interfaceLocale
    @ObservedObject var guide: GuidedTour
    var body: some View {
        let _ = interfaceLocale // Rebuild plain translated strings on live language changes.
        GeometryReader { geometry in
            let frame = geometry.frame(in: .global)
            let highlight = guide.highlight(in: frame)
            let top = max(16,geometry.safeAreaInsets.top + 12)
            let bottom = max(24,geometry.safeAreaInsets.bottom + 12)
            let safe = CGRect(x: 16,y: top,width: max(1,geometry.size.width-32),height: max(1,geometry.size.height-top-bottom-64))
            let area = TourLayout.cardArea(target: highlight,safe: safe)
            ZStack {
                Color.clear.contentShape(Rectangle()).onTapGesture { }
                Path { path in
                    path.addRect(CGRect(origin: .zero,size: geometry.size))
                    if let highlight { path.addRoundedRect(in: highlight,cornerSize: CGSize(width: 8,height: 8)) }
                }.fill(.black.opacity(0.6),style: FillStyle(eoFill: true)).allowsHitTesting(false)
                if let highlight {
                    RoundedRectangle(cornerRadius: 8).stroke(.red,lineWidth: 3)
                        .frame(width: highlight.width,height: highlight.height)
                        .position(x: highlight.midX,y: highlight.midY).allowsHitTesting(false)
                        .accessibilityElement().accessibilityLabel(guide.step?.title ?? "")
                        .accessibilityIdentifier("guide-highlight")
                }
                if let step = guide.step {
                    VStack(alignment: .leading,spacing: 12) {
                        HStack {
                            Label(L10n.tr("guide.title"),systemImage: "lightbulb")
                            Spacer(); Text("\(guide.index+1) / \(guide.steps.count)").monospacedDigit()
                        }.font(.caption).foregroundStyle(.secondary)
                        Text(step.title).font(.title3.weight(.semibold)).accessibilityIdentifier("guide-step-title")
                        ScrollView { Text(step.detail).frame(maxWidth: .infinity,alignment: .leading) }
                            .font(.body).accessibilityIdentifier("guide-step-detail")
                        #if os(iOS)
                        Text(L10n.tr("guide.swipe")).font(.caption).foregroundStyle(.secondary)
                        #endif
                    }.padding(18).frame(width: min(400,area.width),height: min(260,area.height))
                        .background(Color(white: 0.12),in: RoundedRectangle(cornerRadius: 16))
                        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.2)))
                        .position(x: area.midX,y: area.midY)
                }
                VStack {
                    Spacer()
                    HStack(spacing: 14) {
                        Button(L10n.tr("guide.previous"),action: guide.previous).disabled(guide.index == 0)
                            .accessibilityIdentifier("guide-previous")
                        Button(L10n.tr(guide.canContinue ? "guide.openSettings" : "guide.next")) {
                            if guide.canContinue { guide.finishAndContinue() } else { guide.next() }
                        }.disabled(guide.index + 1 >= guide.steps.count && !guide.canContinue)
                            .accessibilityIdentifier("guide-next")
                            #if os(macOS)
                            .keyboardShortcut(.defaultAction)
                            #endif
                        Spacer()
                        Button(L10n.tr("guide.close"),action: guide.close).buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("guide-close")
                            #if os(macOS)
                            .keyboardShortcut(.cancelAction)
                            #endif
                    }.buttonStyle(.bordered).padding(.horizontal,20).padding(.bottom,bottom)
                }
            }.foregroundStyle(.white).tint(.orange)
                .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { guide.swipe(translation: $0.translation) })
        }.accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
            .accessibilityIdentifier("quick-guide")
            .accessibilityAction(.escape) { guide.close() }
    }
}
