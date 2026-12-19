import AppKit
import SwiftUI
import PhotonsLocalization
import PhotonsPanorama

/// Zero-hit locator view for the panorama window's SwiftUI controls (same pattern as the export
/// sheet's probes): it draws nothing, takes no layout space and `hitTest` returns nil. Its frame is
/// the exact frame of the control it is attached to, so tests can measure layout and send real
/// mouse events at the checkbox box / button centre. `label` mirrors the visible text of the
/// control or status line when the view passes one.
final class PanoramaProbe: NSView {
    private(set) var rowID: String = ""
    private(set) var label: String = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = false
    }

    required init?(coder: NSCoder) { fatalError("PanoramaProbe is created in code") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isOpaque: Bool { false }

    func update(rowID: String, label: String) {
        self.rowID = rowID
        self.label = label
    }
}

struct PanoramaProbeHost: NSViewRepresentable {
    var rowID: String
    var label: String = ""

    func makeNSView(context: Context) -> PanoramaProbe {
        let probe = PanoramaProbe()
        probe.update(rowID: rowID, label: label)
        return probe
    }

    func updateNSView(_ probe: PanoramaProbe, context: Context) {
        probe.update(rowID: rowID, label: label)
    }
}

/// 792 — 全景合成窗口：实时预览舞台 + 投影三选一 + 自动裁切开关 + 合成/取消。
public struct PanoramaWindowView: View {
    @Bindable public var model: PanoramaComposeModel
    public var onCancel: () -> Void

    public init(model: PanoramaComposeModel, onCancel: @escaping () -> Void = {}) {
        self.model = model
        self.onCancel = onCancel
    }

    private var controlsEnabled: Bool {
        switch model.phase {
        case .analyzing, .failed, .composing:
            return false
        case .ready, .rendering:
            return true
        }
    }

    private var isComposing: Bool {
        model.phase == .composing
    }

    /// The stage sits on `NSColor.canvasMatte`, which the user can set to a light backdrop (315).
    /// The chip keeps a fixed dark capsule because it always carries white text; the remaining stage
    /// text chooses black or white by the matte's actual luminance so both light and dark backdrops
    /// stay readable.
    private var stageUsesDarkText: Bool {
        let colour = NSColor.canvasMatte.usingColorSpace(.sRGB) ?? NSColor.canvasMatte
        let luminance = 0.299 * colour.redComponent
            + 0.587 * colour.greenComponent
            + 0.114 * colour.blueComponent
        return luminance > 0.55
    }

    private var stageForeground: Color {
        stageUsesDarkText ? Color.black : Color.white
    }

    private func stageForeground(_ opacity: Double) -> Color {
        stageUsesDarkText ? Color.black.opacity(opacity) : Color.white.opacity(opacity)
    }

    private var infoText: String {
        switch model.phase {
        case .analyzing, .rendering:
            return model.progressText
        case .ready:
            return model.statusText
        case .composing:
            return model.composeProgress.isEmpty ? model.progressText : model.composeProgress
        case .failed:
            return ""
        }
    }

    private var cancelTitle: String {
        isComposing ? Loc.t("取消合成") : Loc.t("取消")
    }

    private var composeTitle: String {
        isComposing ? Loc.t("合成中…") : Loc.t("合成")
    }

    public var body: some View {
        VStack(spacing: 0) {
            stage
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 4)

            controls
                .padding(.horizontal, 16)
                .padding(.top, 12)

            statusRow
                .padding(.horizontal, 16)
                .padding(.top, 8)

            if let banner = model.errorBanner {
                Text(banner)
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(PanoramaProbeHost(rowID: "panorama.banner", label: banner))
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
            }

            actionRow
                .padding(.horizontal, 16)
                .padding(.top, 10)

            footer
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - stage

    private var stage: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .canvasMatte))
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
            stageContent
        }
        .overlay(alignment: .topLeading) {
            Text(Loc.t("实时预览"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.black.opacity(0.55)))
                .padding(12)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .background(PanoramaProbeHost(rowID: "panorama.stage"))
    }

    @ViewBuilder
    private var stageContent: some View {
        ZStack {
            if let image = model.previewImage {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .padding(16)
                    .accessibilityIdentifier("panorama.preview")
                    .background(PanoramaProbeHost(rowID: "panorama.preview"))
            }

            switch model.phase {
            case .analyzing:
                VStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(stageForeground)
                    Text(model.progressText.isEmpty ? Loc.t("正在分析照片…") : model.progressText)
                        .font(.system(size: 12))
                        .foregroundStyle(stageForeground(0.75))
                }
                .padding(.horizontal, 24)
            case .rendering:
                EmptyView()
            case .failed(let message):
                VStack(spacing: 6) {
                    Text(Loc.t("无法合成全景"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(stageForeground)
                    Text(message)
                        .font(.system(size: 12))
                        .foregroundStyle(stageForeground(0.78))
                    Text(Loc.t("请确认照片之间有足够的重叠（建议 30% 以上），并包含共同的细节。"))
                        .font(.system(size: 11))
                        .foregroundStyle(stageForeground(0.58))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 36)
                .background(PanoramaProbeHost(rowID: "panorama.failed",
                                              label: Loc.t("无法合成全景")))
            case .composing:
                Color.black.opacity(0.18)
            case .ready:
                EmptyView()
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if model.phase == .rendering {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(stageForeground)
                    Text(Loc.t("更新预览…"))
                        .font(.system(size: 11))
                        .foregroundStyle(stageForeground(0.78))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.black.opacity(0.5)))
                .padding(12)
            }
        }
    }

    // MARK: - controls

    private var controls: some View {
        HStack(spacing: 12) {
            Text(Loc.t("投影"))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Picker("", selection: Binding(get: { model.projection },
                                          set: { model.selectProjection($0) })) {
                Text(Loc.t("透视")).tag(RotationPanoramaProjection.perspective)
                Text(Loc.t("球面")).tag(RotationPanoramaProjection.spherical)
                Text(Loc.t("圆柱")).tag(RotationPanoramaProjection.cylindrical)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 216)
            .disabled(!controlsEnabled)
            .accessibilityIdentifier("panorama.projection")
            .background(PanoramaProbeHost(rowID: "panorama.projection"))

            Spacer(minLength: 8)

            Toggle(Loc.t("自动裁切到没有黑边"),
                   isOn: Binding(get: { model.autoCrop },
                                 set: { model.setAutoCrop($0) }))
                .toggleStyle(.checkbox)
                .font(.system(size: 12))
                .disabled(!controlsEnabled)
                .accessibilityIdentifier("panorama.autoCrop")
                .background(PanoramaProbeHost(rowID: "panorama.autoCrop"))
        }
    }

    private var statusRow: some View {
        HStack(spacing: 8) {
            if model.phase == .composing {
                ProgressView()
                    .controlSize(.small)
            }
            Text(infoText)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("panorama.status")
                .background(PanoramaProbeHost(rowID: "panorama.status", label: infoText))
            Spacer(minLength: 0)
        }
        .frame(minHeight: 16, alignment: .leading)
    }

    private var actionRow: some View {
        HStack(spacing: 10) {
            Spacer(minLength: 0)
            Button(cancelTitle) { onCancel() }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("panorama.cancel")
                .background(PanoramaProbeHost(rowID: "panorama.cancel", label: cancelTitle))
            Button(composeTitle) { model.compose() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(model.phase != .ready)
                .frame(minWidth: 86)
                .accessibilityIdentifier("panorama.compose")
                .background(PanoramaProbeHost(rowID: "panorama.compose", label: composeTitle))
        }
    }

    private var footer: some View {
        Text(Loc.t("预览由降采样照片实时生成；合成结果是 16-bit 场景线性 DNG，写入照片库后可直接显影编辑。"))
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
