import AppKit
import PhotonsLocalization

enum WorkspaceGuideStep: String, CaseIterable {
    case library, importing, browse, edit, panorama, export
}

struct WorkspaceGuideHistory {
    let defaults: UserDefaults
    let build: String
    private let key = "photons.mac.guide.seenBuilds"

    init(defaults: UserDefaults = .standard, build: String? = nil) {
        self.defaults = defaults
        let info = Bundle.main.infoDictionary
        self.build = build ?? "\(info?["CFBundleShortVersionString"] ?? "development") (\(info?["CFBundleVersion"] ?? "0"))"
    }

    var hasSeen: Bool { (defaults.stringArray(forKey: key) ?? []).contains(build) }

    func markSeen() {
        if !hasSeen { defaults.set((defaults.stringArray(forKey: key) ?? []) + [build], forKey: key) }
    }
}

private final class GuideCard: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        StudioTheme.raised.setFill()
        outline.fill()
        NSColor.separatorColor.setStroke()
        outline.stroke()
    }
}

@MainActor
final class WorkspaceGuide: NSView {
    private weak var workspace: WorkspaceRootView?
    private weak var previousResponder: NSResponder?
    private let history: WorkspaceGuideHistory
    private let card = GuideCard(frame: NSRect(x: 0, y: 0, width: 374, height: 160))
    private let counter = NSTextField(labelWithString: "")
    private let heading = NSTextField(labelWithString: "")
    private let instructions = NSTextField(wrappingLabelWithString: "")
    private let skip = NSButton()
    private let back = NSButton()
    private let next = NSButton()
    private(set) var index = 0
    private var steps: [WorkspaceGuideStep] { WorkspaceGuideStep.allCases }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(workspace: WorkspaceRootView, history: WorkspaceGuideHistory) {
        self.workspace = workspace
        self.history = history
        previousResponder = workspace.window?.firstResponder
        super.init(frame: workspace.bounds)
        autoresizingMask = [.width, .height]
        setAccessibilityIdentifier("workspace.guide")
        addSubview(card)
        counter.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        counter.textColor = .secondaryLabelColor
        heading.font = .systemFont(ofSize: 18, weight: .semibold)
        instructions.font = .systemFont(ofSize: 13)
        for (button, action, name) in [(skip, #selector(finish), "skip"),
                                       (back, #selector(retreat), "back"),
                                       (next, #selector(advance), "next")] {
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
            button.setAccessibilityIdentifier("workspace.guide." + name)
        }
        skip.title = L10n.tr("macGuide.skip")
        back.title = L10n.tr("macGuide.back")
        let buttons = NSStackView(views: [skip, NSView(), back, next])
        buttons.orientation = .horizontal
        buttons.spacing = 6
        let stack = NSStackView(views: [counter, heading, instructions, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor),
            instructions.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        updateStep()
    }

    required init?(coder: NSCoder) { nil }

    private func updateStep() {
        let key = "macGuide." + steps[index].rawValue
        counter.stringValue = "\(index + 1) / \(steps.count)"
        heading.stringValue = L10n.tr(key + ".title")
        instructions.stringValue = L10n.tr(key + ".body")
        back.isEnabled = index > 0
        next.title = L10n.tr(index + 1 == steps.count ? "guide.openSettings" : "macGuide.next")
        needsLayout = true
        needsDisplay = true
        if let window {
            NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
                .announcement: [counter.stringValue, heading.stringValue, instructions.stringValue].joined(separator: ". "),
                .priority: NSAccessibilityPriorityLevel.high.rawValue
            ])
        }
    }

    func restart() {
        index = 0
        updateStep()
    }

    @objc func advance() {
        if index + 1 == steps.count {
            finish()
            SettingsWindowController.shared.openGuidedSettings()
            return
        }
        index += 1
        updateStep()
    }

    @objc func retreat() {
        guard index > 0 else { return }
        index -= 1
        updateStep()
    }

    @objc func finish() {
        let editor = window
        history.markSeen()
        removeFromSuperview()
        if let previousResponder { editor?.makeFirstResponder(previousResponder) }
    }

    var focusRect: NSRect {
        guard let target = workspace?.guideTarget(for: steps[index]), !target.isHiddenOrHasHiddenAncestor else { return .zero }
        return convert(target.bounds, from: target).insetBy(dx: -3, dy: -3).intersection(bounds)
    }

    override func draw(_ dirtyRect: NSRect) {
        let shade = NSBezierPath(rect: bounds)
        shade.windingRule = .evenOdd
        let focus = focusRect
        if !focus.isEmpty { shade.appendRoundedRect(focus, xRadius: 6, yRadius: 6) }
        NSColor.black.withAlphaComponent(0.48).setFill()
        shade.fill()
        if !focus.isEmpty {
            let ring = NSBezierPath(roundedRect: focus.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5)
            NSColor.controlAccentColor.setStroke()
            ring.lineWidth = 2
            ring.stroke()
        }
    }

    override func layout() {
        super.layout()
        let margin: CGFloat = 12
        let width = min(374, bounds.width - 2 * margin)
        instructions.preferredMaxLayoutWidth = max(1, width - 32)
        let height = 32 + counter.intrinsicContentSize.height + heading.intrinsicContentSize.height
            + instructions.intrinsicContentSize.height + next.intrinsicContentSize.height + 30
        let focus = focusRect
        let clampX = { (x: CGFloat) in max(margin, min(x, self.bounds.width - width - margin)) }
        let clampY = { (y: CGFloat) in max(margin, min(y, self.bounds.height - height - margin)) }
        var x = clampX(focus.midX - width / 2), y = focus.maxY + margin
        if focus.isEmpty {
            x = clampX(bounds.midX - width / 2)
            y = bounds.midY - height / 2
        } else if y + height > bounds.height - margin {
            if focus.minY >= height + 2 * margin { y = focus.minY - height - margin }
            else {
                y = focus.midY - height / 2
                let right = focus.maxX + margin
                x = right + width <= bounds.width - margin ? right : clampX(focus.minX - width - margin)
            }
        }
        card.frame = NSRect(x: x, y: clampY(y), width: width, height: height)
        needsDisplay = true
    }
}
