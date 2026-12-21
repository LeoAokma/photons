import PhotonsLocalization
import AppKit
import SwiftUI
import PhotonsWorkspaceUI
import Metal
import PhotonsCore

/// A process-wide target keeps ⌘, working with an export/tool window in front, too.
@MainActor
public final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    let tour = GuidedTour()
    public static let shared = SettingsWindowController()
    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 550),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = L10n.tr("df3d58c7d84b")
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SettingsView(tour:tour))
        super.init(window: window)
        window.delegate=self
        window.center()
        window.setFrameAutosaveName("PhotonsSettings")
    }
    public required init?(coder: NSCoder) { fatalError("no nib") }

    func openGuidedSettings() {
        openSettings(nil)
        tour.start(SettingsView.tourSteps)
    }

    public func windowWillClose(_ notification: Notification) { tour.close() }

    @objc func replayWorkspaceGuide(_ sender: Any?) {
        let editor = NSApp.orderedWindows.lazy.compactMap { $0.windowController as? EditorWindowController }.first
            ?? NSApp.windows.lazy.compactMap { $0.windowController as? EditorWindowController }.first
        guard let editor, let editorWindow = editor.window else { return }
        tour.close()
        window?.orderOut(sender)
        editorWindow.deminiaturize(sender)
        editor.showWindow(sender)
        editorWindow.makeKeyAndOrderFront(sender)
        editor.replayWorkspaceGuide()
    }

    @objc public func openSettings(_ sender: Any?) {
        showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
        NSApp.activate(ignoringOtherApps: true)
    }
}

private enum SettingsPage: String, CaseIterable, Identifiable {
    case general, workspace, hdr, performance, libraries, cache, help
    var id: String { rawValue }
    var title: String {
        switch self { case .help: return L10n.tr("workspaceHelp.title"); case .cache: return L10n.tr("cache.title"); case .general: return L10n.tr("835b700e028c"); case .libraries: return L10n.tr("df3be042e1cf"); case .workspace: return L10n.tr("37979829426b"); case .hdr: return L10n.tr("f02381de45eb"); case .performance: return L10n.tr("58d26314335d") }
    }
    var symbol: String {
        switch self { case .help: return "questionmark.circle"; case .cache: return "internaldrive"; case .general: return "gearshape"; case .libraries: return "photo.stack"; case .workspace: return "rectangle.3.group"; case .hdr: return "sun.max"; case .performance: return "cpu" }
    }
    var subtitle: String {
        switch self {
        case .help: return L10n.tr("workspaceHelp.subtitle")
        case .cache: return L10n.tr("cache.subtitle")
        case .general: return L10n.tr("acb3664262f1")
        case .libraries: return L10n.tr("74ff79c4bef3")
        case .workspace: return L10n.tr("886ed0494986")
        case .hdr: return L10n.tr("3c98d56527cc")
        case .performance: return L10n.tr("727c570a573c")
        }
    }
}

enum GeneralSettingsTab { case preferences, cameraBodies, lenses }

struct SettingsView: View {
    static var tourSteps: [TourStep] {
        [TourStep("settings.mac.entry",target:"settings.general")] + SettingsPage.allCases.flatMap { page -> [TourStep] in
            if page == .general {
                return ["general","cameraBodies","lenses"].map { TourStep("settings.mac."+$0,target:"settings.general.tabs") }
            }
            return [TourStep("settings.mac."+page.rawValue,target:"settings."+page.rawValue)]
        }
    }
    @ObservedObject private var tour: GuidedTour
    @State private var page: SettingsPage = .general
    @State private var generalTab: GeneralSettingsTab
    @Bindable private var preferences = ApplicationPreferences.shared
    @State private var decoderPreference = DecoderVersionPreference.setting
    @State private var backdrop = CanvasBackdrop.current
    @State private var concurrency = ProcessingPreferences.thumbnailConcurrency
    private let deviceName = MTLCreateSystemDefaultDevice()?.name
    private let cameraBodyLibrary: CameraBodyLibrary
    private let lensLibrary: LCCProfileLibraryModel

    init(generalTab: GeneralSettingsTab = .preferences, cameraBodyLibrary: CameraBodyLibrary = .shared,
         lensLibrary: LCCProfileLibraryModel = .shared, tour: GuidedTour? = nil) {
        self.tour=tour ?? GuidedTour()
        _generalTab = State(initialValue: generalTab)
        self.cameraBodyLibrary = cameraBodyLibrary
        self.lensLibrary = lensLibrary
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("PHOTONS").font(.system(size: 12, weight: .semibold, design: .rounded))
                    .tracking(2).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.vertical, 22)
                ForEach(SettingsPage.allCases) { item in
                    Button { page = item } label: {
                        Label(item.title, systemImage: item.symbol)
                            .font(.system(size: 12, weight: page == item ? .semibold : .regular))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12).padding(.vertical, 11)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .background(page == item ? Color.primary.opacity(0.09) : .clear,
                                in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityIdentifier("settings.page.\(item.rawValue)")
                    .tourTarget("settings."+item.rawValue,in:tour)
                    .accessibilityAddTraits(page == item ? .isSelected : [])
                }
                Spacer()
                Text(L10n.tr("6746e89bd14e")).font(.system(size: 11)).foregroundStyle(.secondary).padding(12)
            }
            .padding(.horizontal, 12).frame(width: 172)
            .background(Color(nsColor: StudioTheme.panel))
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text(page.title).font(.system(size: 23, weight: .semibold))
                Text(page.subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        switch page {
                        case .general: general
                        case .libraries: LibraryHistoryView()
                        case .workspace: workspace
                        case .hdr: hdr
                        case .performance: performance
                        case .cache: PreviewCacheSettingsView()
                        case .help:
                            Button(L10n.tr("workspaceHelp.replay")) {
                                SettingsWindowController.shared.replayWorkspaceGuide(nil)
                            }
                            .accessibilityIdentifier("settings.help.replay")
                        }
                    }.padding(.top, 20).padding(.bottom, 16)
                }
            }.padding(28).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(Color(nsColor: StudioTheme.raised))
        .tourOverlay(tour)
        .onChange(of:tour.step?.id,initial:true) { _,id in
            guard let id=id?.split(separator:".").last else {return}
            switch id {
            case "entry","general": page = .general;generalTab = .preferences
            case "cameraBodies": page = .general;generalTab = .cameraBodies
            case "lenses": page = .general;generalTab = .lenses
            default: if let next=SettingsPage(rawValue:String(id)) {page=next}
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .canvasBackdropDidChange)) { _ in
            backdrop = CanvasBackdrop.current
        }
        .onReceive(NotificationCenter.default.publisher(for: .photonsPreferencesDidChange)) { _ in refreshStatus() }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in refreshStatus() }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in refreshStatus() }
    }

    @AppStorage("photons.language") private var language = L10n.defaultLanguage
    private var general:some View {
        VStack(alignment: .leading, spacing: 20) {
            Picker(L10n.tr("835b700e028c"), selection: $generalTab) {
                Text(L10n.tr("cameraBodies.generalTab")).tag(GeneralSettingsTab.preferences)
                Text(L10n.tr("cameraBodies.title")).tag(GeneralSettingsTab.cameraBodies)
                Text(L10n.tr("lensInfo.title")).tag(GeneralSettingsTab.lenses)
            }.pickerStyle(.segmented).labelsHidden().accessibilityIdentifier("settings.general.tabs").tourTarget("settings.general.tabs",in:tour)
            switch generalTab {
            case .preferences: generalOptions
            case .cameraBodies: CameraBodySettingsView(library: cameraBodyLibrary)
            case .lenses: LensInfoSettingsView(model: lensLibrary)
            }
        }
    }
    private var generalOptions:some View {
        VStack(alignment:.leading,spacing:18) {
        group(L10n.tr("9f6fee1aba17")) {
            Picker(L10n.tr("da9054ac44be"),selection:$language) {
                Text(L10n.tr("4eaa632ed776")).tag("zh-Hans");Text("English").tag("en")
            }.accessibilityIdentifier("settings.language")
            Text(L10n.tr("ee45ba7af403")).settingsHint()
        }
        group(L10n.tr("decoder.title")) {
            Picker(L10n.tr("decoder.preference"), selection: Binding(get: { decoderPreference }, set: {
                decoderPreference = $0
                DecoderVersionPreference.setSetting($0)
            })) {
                ForEach(DecoderVersionPreference.Preference.allCases, id: \.self) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).accessibilityIdentifier("settings.decoderPreference")
            SettingsSecondaryNote(text: L10n.tr("decoder.cost"), identifier: "settings.decoderPreference.note")
                .frame(height: 18)
        }
        group(L10n.tr("5467922dce50")) {
            Picker(L10n.tr("settings.historyDepth"),selection:$preferences.historyDepth) {
                ForEach(ApplicationPreferences.historyDepthOptions,id:\.self) {Text(L10n.tr("settings.historyCount",String($0))).tag($0)}
            }.accessibilityIdentifier("settings.historyDepth")
            Text(L10n.tr("settings.historyHint")).settingsHint()
        }
        }
    }
    private var workspace: some View {
        Group {
            group(L10n.tr("86a63f23a076")) {
                Picker(L10n.tr("785d65c70fde"), selection: $preferences.appearance) {
                    ForEach(WorkspaceAppearance.allCases, id: \.self) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented).accessibilityIdentifier("settings.appearance")
                Text(L10n.tr("8e8cb3a30cd2")).settingsHint()
            }
            group(L10n.tr("3906276fd1bd")) {
                Picker(L10n.tr("971d8601d9ef"), selection: Binding(get: { backdrop }, set: {
                    backdrop = $0; CanvasBackdrop.set($0)
                })) {
                    Text(L10n.tr("79551187b83c")).tag(CanvasBackdrop.dark)
                    Text(L10n.tr("4f0126e18c78")).tag(CanvasBackdrop.midGrey)
                    Text(L10n.tr("fe07a094f39e")).tag(CanvasBackdrop.light)
                }.accessibilityIdentifier("settings.canvasBackdrop")
                Text(L10n.tr("6d2382ffa01b")).settingsHint()
            }
            group(L10n.tr("56410fc65314")) {
                Toggle(L10n.tr("ab39ddf5d95d"), isOn: $preferences.reopenLibrary)
                    .accessibilityIdentifier("settings.reopenLibrary")
                Toggle(L10n.tr("settings.releaseDiskAccess"), isOn: $preferences.releaseDiskAccess)
                    .accessibilityIdentifier("settings.releaseDiskAccess")
                Text(L10n.tr("settings.releaseDiskAccessHint")).settingsHint()
            }
        }
    }

    private var hdr: some View {
        Group {
            group(L10n.tr("ef14a0c17fbe")) {
                Toggle(L10n.tr("03e08145d393"), isOn: $preferences.hdrPreview)
                    .accessibilityIdentifier("settings.hdrPreview")
                Text(L10n.tr("5ccdb424dd76"))
                    .settingsHint()
            }
            group(L10n.tr("c71d0bca46eb")) {
                Label(L10n.tr("10c90668a3ab"), systemImage: "photo.badge.checkmark")
                Text(L10n.tr("4cc9cdf1a1d8"))
                    .settingsHint()
                Text(L10n.tr("12395fe07d46")).settingsHint()
            }
        }
    }

    private var performance: some View {
        Group {
            group(L10n.tr("018be97547b4")) {
                Picker(L10n.tr("0fb008493588"), selection: $preferences.processing) {
                    ForEach(ProcessingPolicy.allCases, id: \.self) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented).accessibilityIdentifier("settings.processing")
                Text(L10n.tr("bb7c48e8d7fc"))
                    .settingsHint()
                LabeledContent(L10n.tr("0a418653465e"), value: "\(concurrency)")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            group(L10n.tr("70a474eff9ef")) {
                LabeledContent(L10n.tr("ec2dfc19ec2f"), value: deviceName == nil ? L10n.tr("a3073210cfd1") : L10n.tr("6b522b15a417"))
                if let deviceName { Text(deviceName).settingsHint() }
                Text(L10n.tr("50456a97e64e")).settingsHint()
                Divider().padding(.vertical, 3)
                Toggle(L10n.tr("b43d3c8a5e31"), isOn: $preferences.denoiseGPU)
                    .disabled(deviceName == nil)
                    .accessibilityIdentifier("settings.denoiseGPU")
                Text(L10n.tr("e4be6cfc2997"))
                    .settingsHint()
            }
        }
    }

    private func refreshStatus() { concurrency = ProcessingPreferences.thumbnailConcurrency }
    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            content().font(.system(size: 13))
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension View {
    func settingsHint() -> some View {
        font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .lineSpacing(3)
    }
}

struct SettingsSecondaryNote: NSViewRepresentable {
    let text: String
    let identifier: String

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: 11)
        field.textColor = .secondaryLabelColor
        field.lineBreakMode = .byWordWrapping
        field.maximumNumberOfLines = 2
        field.setAccessibilityIdentifier(identifier)
        field.identifier = NSUserInterfaceItemIdentifier(identifier)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        if field.stringValue != text { field.stringValue = text }
        field.font = .systemFont(ofSize: 11)
        field.textColor = .secondaryLabelColor
        field.setAccessibilityIdentifier(identifier)
        field.identifier = NSUserInterfaceItemIdentifier(identifier)
    }
}
