import AppKit
import PhotonsLocalization
import PhotonsWorkspaceUI
import SwiftUI

@MainActor
final class SubscriptionWindow: NSObject, NSWindowDelegate {
    static let shared = SubscriptionWindow()
    private var window: NSWindow?

    @objc func showSubscriptions(_ sender: Any?) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let view = PhotonsSubscriptionView { [weak self] _ in self?.window?.close() }
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.title = L10n.tr("subscription.title")
        window.setContentSize(NSSize(width: 540, height: 620))
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { window = nil }
}
