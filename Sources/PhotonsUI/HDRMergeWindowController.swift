import AppKit
import SwiftUI
import PhotonsCatalog
import PhotonsLocalization

/// 798 — the independent (non-modal) HDR merge window. `shared` is the menu's destination; tests
/// construct their own instances so they can inject offscreen dependencies.
@MainActor
public final class HDRMergeWindowController: NSWindowController, NSWindowDelegate {
    public static let shared = HDRMergeWindowController()

    public private(set) var model: HDRMergeWindowModel?
    public private(set) var presentedAssets: [Asset] = []

    /// Set for the duration of a successful close so `windowWillClose` does not mistake it for a
    /// user cancel (the result is already in the library).
    private var successClose = false

    public init() {
        super.init(window: nil)
    }

    public required init?(coder: NSCoder) { fatalError("no nib") }

    /// Menu entry point. Ignores selections the menu already blocks, reuses the existing window
    /// when the same assets are still presented, otherwise replaces it with a fresh presentation.
    public func open(session: CatalogSession, assets: [Asset]) {
        guard assets.count >= 2 else { return }
        if window != nil, presentedAssets.map(\.id) == assets.map(\.id) {
            showWindow(nil)
            window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        if window != nil || model != nil {
            teardownCurrentWindow()
        }
        present(session: session, assets: assets)
    }

    public func present(session: CatalogSession, assets: [Asset],
                        dependencies: HDRMergeWindowDependencies = .init()) {
        if let existing = window, model != nil,
           presentedAssets.map(\.id) == assets.map(\.id) {
            if dependencies.offscreenForTesting {
                showWindow(nil)
                existing.setFrameOrigin(NSPoint(x: -20000, y: -20000))
            } else {
                showWindow(nil)
                existing.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
            return
        }
        if window != nil || model != nil {
            teardownCurrentWindow()
        }

        let model = HDRMergeWindowModel(session: session, assets: assets,
                                         dependencies: dependencies)
        model.onFinished = { [weak self] _ in self?.closeAfterSuccess() }
        let hosting = HDRMergeHostingController(
            rootView: HDRMergeWindowView(model: model,
                                         onCancel: { [weak self] in self?.cancelAndClose() }))
        // Let the window own its size; SwiftUI's ideal size would collapse it to a sliver.
        hosting.sizingOptions = []

        let frameRect = NSRect(x: 0, y: 0, width: 1000, height: 720)
        let styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        let window: NSWindow = dependencies.offscreenForTesting
            ? HDRMergeOffscreenWindow(contentRect: frameRect, styleMask: styleMask,
                                      backing: .buffered, defer: false)
            : NSWindow(contentRect: frameRect, styleMask: styleMask,
                       backing: .buffered, defer: false)
        window.title = Loc.t("HDR 合成")
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 720, height: 520)
        window.contentViewController = hosting
        window.setContentSize(NSSize(width: 1000, height: 720))
        window.delegate = self

        self.model = model
        self.presentedAssets = assets
        self.window = window
        self.successClose = false

        if dependencies.offscreenForTesting {
            window.collectionBehavior = [.transient, .ignoresCycle]
            window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        } else {
            centreOnAppScreen(window)
        }

        showWindow(nil)
        if dependencies.offscreenForTesting {
            window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        } else {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        model.start()
    }

    public func cancelAndClose() {
        model?.cancel()
        close()
    }

    public func windowWillClose(_ notification: Notification) {
        if let closing = notification.object as? NSWindow, closing !== window { return }
        if !successClose {
            model?.windowDidClose()
        }
        successClose = false
        model = nil
        presentedAssets = []
    }

    private func closeAfterSuccess() {
        successClose = true
        model?.onFinished = nil
        close()
    }

    private func teardownCurrentWindow() {
        model?.onFinished = nil
        model?.windowDidClose()
        if window != nil {
            successClose = false
            close()
        }
        model = nil
        presentedAssets = []
        successClose = false
    }

    /// Same rule as the settings window: centre on the screen the app's key/main window is on,
    /// falling back to `NSScreen.main`.
    private func centreOnAppScreen(_ window: NSWindow) {
        let appScreen = NSApp.keyWindow?.screen ?? NSApp.mainWindow?.screen ?? NSScreen.main
        guard let screen = appScreen else { window.center(); return }
        let visible = screen.visibleFrame
        let size = window.frame.size
        window.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2,
                                      y: visible.midY - size.height / 2))
    }
}

/// Offscreen test windows must be allowed to leave every screen; AppKit otherwise clamps a titled
/// window back to the screen edge during ordering (the same measured rule `TestWindows.Window` uses).
private final class HDRMergeOffscreenWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// NSHostingController clears the window's minimum size during its first layout pass; re-assert the
/// window's documented 720×520 minimum after every layout so the user cannot shrink it below that.
private final class HDRMergeHostingController: NSHostingController<HDRMergeWindowView> {
    override func viewDidLayout() {
        super.viewDidLayout()
        guard let window = view.window else { return }
        let minFrame = NSSize(width: 720, height: 520)
        guard window.minSize != minFrame else { return }
        window.minSize = minFrame
        window.contentMinSize = window.contentRect(
            forFrameRect: NSRect(origin: .zero, size: minFrame)).size
    }
}
