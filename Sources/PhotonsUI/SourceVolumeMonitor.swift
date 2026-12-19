import AppKit
import PhotonsCatalog

/// A mount is a reason to check for replacements, not permission to use a
/// previously disconnected source. Only the folder button requests a reconnect.
/// Observer tokens are confined to initialization and deinit. The worker
/// touches only the catalog's synchronized connection API. All UI callbacks
/// (including failed retries) are delivered on the main actor.
final class SourceVolumeMonitor: @unchecked Sendable {
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []
    private let queue = DispatchQueue(label: "photons.source-connections", qos: .userInitiated)
    private let catalog: Catalog
    private let changed: @MainActor (Error?) -> Void

    @MainActor
    init(catalog: Catalog, workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
         application: NotificationCenter = .default,
         changed: @escaping @MainActor (Error?) -> Void) {
        self.catalog = catalog
        self.changed = changed
        for (center, event) in [(workspace, NSWorkspace.didUnmountNotification),
                                (workspace, NSWorkspace.didMountNotification),
                                (workspace, NSWorkspace.didWakeNotification),
                                (application, NSApplication.didBecomeActiveNotification)] {
            let observer = center.addObserver(forName: event, object: nil, queue: .main) { [weak self] note in
                let unmounted = note.name == NSWorkspace.didUnmountNotification
                    ? note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL : nil
                MainActor.assumeIsolated {
                    self?.perform { library in
                        if let unmounted {
                            try library.volumeDidUnmount(at: unmounted)
                        } else {
                            try library.refreshRootStatus(reconnectOffline: false)
                        }
                    }
                }
            }
            tokens.append((center, observer))
        }
    }

    deinit {
        for (center, observer) in tokens { center.removeObserver(observer) }
    }

    @MainActor
    func reconnect(_ id: String, completion: @escaping @MainActor (Error?) -> Void) {
        perform({ try $0.reconnectSourceRoot(id: id) }, completion: completion)
    }

    /// Probing a disk and resolving bookmarks can block. Order these operations
    /// with Finder notifications, then publish on the UI queue for this library only.
    @MainActor
    private func perform(_ action: @escaping @Sendable (Catalog) throws -> Void,
                         completion: (@MainActor (Error?) -> Void)? = nil) {
        queue.async { [weak self] in
            guard let self else { return }
            let result = Result { try action(self.catalog) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let error: Error?
                switch result {
                case .success: error = nil
                case .failure(let failure): error = failure
                }
                self.changed(error)
                completion?(error)
            }
        }
    }
}
