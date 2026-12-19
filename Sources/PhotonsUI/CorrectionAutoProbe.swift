import AppKit
import SwiftUI

// MARK: - 785 — the 校正 card's two auto-wand frame probes

/// The frame of one of the 校正 card's two auto buttons (色差 / 暗角), and whether any chrome drew
/// around it.
///
/// Exact same shape as `LightAutoProbe` / `BlackLevelAutoProbe`, because these buttons are the same
/// control family: a bare 14 pt `wand.and.stars` with a 20×18 hit area and no bottom, no border, no
/// capsule. `kind` says which button this probe belongs to ("ca" / "vignette").
final class CorrectionAutoProbe: NSView {

    private(set) var kind: String = ""

    func update(_ kind: String) {
        self.kind = kind
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = false
    }

    required init?(coder: NSCoder) { fatalError("CorrectionAutoProbe is created in code") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isOpaque: Bool { false }

    var hasBorder: Bool {
        var view: NSView? = self
        var depth = 0
        while let current = view, depth < 4 {
            if let layer = current.layer,
               layer.borderWidth > 0 || (layer.backgroundColor.map { $0.alpha > 0.001 } ?? false) {
                return true
            }
            if let button = current as? NSButton, button.isBordered { return true }
            view = current.superview
            depth += 1
        }
        return false
    }
}

struct CorrectionAutoProbeHost: NSViewRepresentable {
    let kind: String

    func makeNSView(context: Context) -> CorrectionAutoProbe {
        let probe = CorrectionAutoProbe()
        probe.update(kind)
        return probe
    }

    func updateNSView(_ probe: CorrectionAutoProbe, context: Context) {
        probe.update(kind)
    }
}
