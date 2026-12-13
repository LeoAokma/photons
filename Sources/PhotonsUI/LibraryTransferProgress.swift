import AppKit
import PhotonsCatalog
import PhotonsLocalization

@MainActor
enum LibraryTransferProgress {
    static func run<T>(in window: NSWindow, title: String,
                       operation: @escaping (LibraryMerge.Progress) throws -> T) async throws -> T {
        try Task.checkCancellation()
        guard window.attachedSheet == nil else { throw CancellationError() }
        let sheet = TransferSheet(title: title)
        sheet.present(in: window)
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            var lastUpdate = -Double.infinity
            return try operation { completed, total in
                // Check on every record, but never enqueue thousands of AppKit updates.
                try Task.checkCancellation()
                let now = ProcessInfo.processInfo.systemUptime
                guard now - lastUpdate >= 0.1 || (total > 0 && completed == total) else { return }
                lastUpdate = now
                DispatchQueue.main.async { sheet.update(completed, total: total) }
            }
        }
        sheet.onCancel = { worker.cancel() }
        let result = await withTaskCancellationHandler {
            await worker.result
        } onCancel: {
            worker.cancel()
        }
        await sheet.dismiss(from: window)
        // If the worker already committed, a late cancellation cannot undo the write.
        return try result.get()
    }
}

@MainActor
private final class TransferSheet: NSObject {
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 436, height: 102),
                                styleMask: [.titled], backing: .buffered, defer: false)
    private let bar = NSProgressIndicator()
    private let count = NSTextField(labelWithString: "")
    private let cancel = NSButton(title: L10n.tr("libraryTransfer.cancel"), target: nil, action: nil)
    private var ended = false
    private var dismissContinuation: CheckedContinuation<Void, Never>?
    var onCancel: (() -> Void)?

    init(title: String) {
        super.init()
        panel.title = title
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        let content = NSView()
        panel.contentView = content
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "photo.stack", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 17, weight: .medium)
        icon.contentTintColor = .controlAccentColor
        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 14, weight: .semibold)
        heading.lineBreakMode = .byTruncatingTail
        count.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        count.textColor = .secondaryLabelColor
        count.setContentCompressionResistancePriority(.required, for: .horizontal)
        bar.style = .bar
        bar.isIndeterminate = true
        bar.setAccessibilityLabel(title)
        cancel.target = self
        cancel.action = #selector(cancelTransfer)
        cancel.keyEquivalent = "\u{1b}"
        // Publication can be one non-interruptible rename with no progress callback.
        // Only offer cancellation when the worker actually reports checkpoints.
        cancel.isHidden = true
        let row = NSStackView(views: [bar, cancel])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 16
        bar.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for view: NSView in [icon, heading, count, row] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 22),
            icon.centerYAnchor.constraint(equalTo: content.topAnchor, constant: 28),
            heading.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            heading.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            heading.trailingAnchor.constraint(lessThanOrEqualTo: count.leadingAnchor, constant: -10),
            count.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -22),
            count.firstBaselineAnchor.constraint(equalTo: heading.firstBaselineAnchor),
            row.leadingAnchor.constraint(equalTo: icon.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: count.trailingAnchor),
            row.centerYAnchor.constraint(equalTo: content.bottomAnchor, constant: -34)
        ])
    }

    func present(in window: NSWindow) {
        window.beginSheet(panel) { [self] _ in
            self.ended = true
            self.panel.orderOut(nil)
            self.dismissContinuation?.resume()
            self.dismissContinuation = nil
        }
        bar.startAnimation(nil)
    }

    func update(_ completed: Int, total: Int) {
        guard !ended, onCancel != nil else { return }
        cancel.isHidden = total <= 0 || completed >= total
        if total > 0 {
            if bar.isIndeterminate { bar.stopAnimation(nil); bar.isIndeterminate = false }
            bar.maxValue = Double(total)
            bar.doubleValue = Double(completed)
            count.stringValue = "\(completed.formatted()) / \(total.formatted())"
        } else if !bar.isIndeterminate {
            count.stringValue = ""
            bar.isIndeterminate = true
            bar.startAnimation(nil)
        }
    }

    @objc private func cancelTransfer() {
        guard !cancel.isHidden, let request = onCancel else { return }
        onCancel = nil
        cancel.isEnabled = false
        count.stringValue = L10n.tr("libraryTransfer.cancelling")
        request()
    }

    func dismiss(from window: NSWindow) async {
        onCancel = nil
        bar.stopAnimation(nil)
        guard !ended else { return }
        // The next dialog must wait for AppKit's actual sheet completion.
        await withCheckedContinuation { continuation in
            dismissContinuation = continuation
            window.endSheet(panel)
        }
    }
}
