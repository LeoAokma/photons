#if os(iOS)
import PhotonsLocalization
import SwiftUI
import PhotonsWorkspaceUI

/// Full-screen settings leave room for the lens/calibration workflow to grow independently.
struct MobileSettingsWorkspace: View {
    @Environment(\.locale) private var interfaceLocale
    @ObservedObject var model: MobileWorkspaceModel
    let showTour: Bool
    @StateObject private var tour=GuidedTour()
    @State private var tab="general"
    @State private var subscriptions = false
    let onShowGuide: () -> Void
    @AppStorage("photons.language") private var languagePreference = "system"
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let _ = interfaceLocale // Rebuild plain translated strings on live language changes.
        TabView(selection:$tab) {
            NavigationStack { MobileSettingsView(model: model, onShowGuide: onShowGuide).toolbar { close } }
                .tabItem { Label(L10n.tr("cameraBodies.generalTab"), systemImage: "gearshape") }.tag("general")
            NavigationStack { MobileSettingsView(libraryOnly: true, model: model).toolbar { close } }
                .tabItem { Label(L10n.tr("ipad.260a1e306790"), systemImage: "photo.stack") }.tag("library")
            NavigationStack { MobileProfilesSheet(model: model).toolbar { close } }
                .tabItem { Label(L10n.tr("ipad.bf744e98a728"), systemImage: "camera.aperture") }.tag("lenses")
        }.preferredColorScheme(.dark).tint(.orange).accessibilityIdentifier("settings-workspace")
            .tourOverlay(tour)
            .sheet(isPresented: $subscriptions) {
                PhotonsSubscriptionView { _ in subscriptions = false }
            }
            .onAppear {
                if showTour { tour.start(["general","library","lenses"].map { TourStep("settings.ipad."+$0) }) }
            }
            .onChange(of:tour.step?.id) { _,id in
                if let name=id?.split(separator:".").last { tab=String(name) }
            }
            .environment(\.locale,Locale(identifier: L10n.resolveLanguage(
                preference: ProcessInfo.processInfo.environment["PHOTONS_LANGUAGE"] ?? languagePreference,
                preferredLanguages: Locale.preferredLanguages)))
    }
    @ToolbarContentBuilder private var close: some ToolbarContent {
        if PhotonsBilling.enabled {
            ToolbarItem(placement: .topBarLeading) {
                Button(L10n.tr("subscription.title")) { subscriptions = true }
                    .accessibilityIdentifier("settings-subscriptions")
            }
        }
        ToolbarItem(placement: .confirmationAction) { Button(L10n.tr("c0b3fbff51cc")) { dismiss() }.accessibilityIdentifier("close-settings") }
    }
}
#endif
