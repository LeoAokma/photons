import SwiftUI
import PhotonsLocalization

public enum ToolTutorial: String, CaseIterable {
    case panoramaMode, shiftWorkspace, perspectiveWorkspace, panoramaExport
    case lccFlat, lccProfile

    public var steps: [TourStep] {
        switch self {
        case .panoramaMode: return [.init("mode.shift"),.init("mode.perspective")]
        case .shiftWorkspace, .perspectiveWorkspace:
            return [.init("panorama.preview"), .init(self == .shiftWorkspace ? "edit.shift" : "edit.perspective",target:"edit.controls"),
                    .init("edit.coverage",target:"panorama.preview"), .init("panorama.export")]
        case .lccFlat:
            #if os(macOS)
            return [.init("flat.reference", target: "flat.select"), .init("flat.pair"), .init("flat.save", target: "flat.apply")]
            #else
            return [.init("flat.reference", target: "lcc.method"), .init("flat.pick", target: "flat.select"), .init("flat.run", target: "lcc.solve")]
            #endif
        case .lccProfile:
            #if os(macOS)
            let result = TourStep("profile.export", target: "profile.result")
            #else
            let result = TourStep("profile.apply", target: "profile.result", fallback: "lcc.solve")
            #endif
            return [.init("profile.setup", target: "profile.gear", fallback: "lcc.method"),
                    .init("profile.solve", target: "lcc.solve"), .init("profile.manual"), result]
        case .panoramaExport: return [.init("output.format"),.init("output.size"),.init("output.save")]
        }
    }
}

/// Tool tutorials follow the first visit to a stage, independently of library or app build.
public struct ToolTutorialHistory {
    public let defaults: UserDefaults
    public let namespace: String
    public init(defaults: UserDefaults = .standard, namespace: String = "photons.toolTutorial.v1") {
        self.defaults=defaults; self.namespace=namespace
    }
    public func hasSeen(_ stage: ToolTutorial) -> Bool { defaults.bool(forKey:namespace+"."+stage.rawValue) }
    public func markSeen(_ stage: ToolTutorial) { defaults.set(true,forKey:namespace+"."+stage.rawValue) }

    static var automatic: Self? {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--demo") {
            guard ProcessInfo.processInfo.arguments.contains("--test-onboarding") else {return nil}
            return .init(defaults:UserDefaults(suiteName:"com.leoaokma.photons.guide-demo")!,
                         namespace:"toolTutorial."+(ProcessInfo.processInfo.environment["PHOTONS_GUIDE_TEST_BUILD"] ?? "demo"))
        }
        #endif
        return .init()
    }
}

public extension GuidedTour {
    func firstVisit(_ stage: ToolTutorial, steps: [TourStep]? = nil) {
        guard let history=ToolTutorialHistory.automatic, !history.hasSeen(stage) else {return}
        start(steps ?? stage.steps,completion:{history.markSeen(stage)})
    }
}

private struct ToolTutorialModifier: ViewModifier {
    let stage: ToolTutorial
    let ready: Bool
    @StateObject private var tour=GuidedTour()
    func body(content: Content) -> some View {
        content.environment(\.toolTutorial,stage)
            .tourOverlay(tour)
            .onChange(of: ready ? stage : nil, initial: true) { _, stage in
                // An imported composite can select the profile tab as inspection finishes.
                // An interrupted stage remains available on its next visit.
                tour.start([])
                if let stage { tour.firstVisit(stage) }
            }
    }
}

extension EnvironmentValues { @Entry var toolTutorial: ToolTutorial? = nil }

public extension View {
    @ViewBuilder func firstVisitTutorial(_ stage: ToolTutorial?, ready: Bool = true) -> some View {
        if let stage { modifier(ToolTutorialModifier(stage:stage, ready:ready)) } else {self}
    }
}

public struct ToolTutorialButton: View {
    @Environment(\.guidedTour) private var tour
    @Environment(\.toolTutorial) private var stage
    public init() {}
    public var body: some View {
        if let tour,let stage {
            Button {
                tour.start(stage.steps,completion:{ ToolTutorialHistory.automatic?.markSeen(stage) })
            } label: { Image(systemName:"questionmark.circle").accessibilityLabel(L10n.tr("guide.title")) }
            .accessibilityIdentifier("tutorial.replay."+stage.rawValue)
            .help(L10n.tr("guide.title"))
        }
    }
}
