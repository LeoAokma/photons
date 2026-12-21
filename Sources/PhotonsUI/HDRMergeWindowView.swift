import AppKit
import SwiftUI
import PhotonsHDRMerge
import PhotonsLocalization

/// 798 — the HDR merge window: low-res preview stage + red ghost legend + deghost picker + merge.
public struct HDRMergeWindowView: View {
    @Bindable public var model: HDRMergeWindowModel
    public var onCancel: () -> Void

    public static let deghostLevels: [HDRMergeDeghost] = [.none, .low, .medium, .high]
    public static let deghostTitles: [String] = [
        Loc.t("去鬼影：无"),
        Loc.t("去鬼影：低"),
        Loc.t("去鬼影：中"),
        Loc.t("去鬼影：高"),
    ]

    public init(model: HDRMergeWindowModel, onCancel: @escaping () -> Void = {}) {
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

    /// The stage sits on `NSColor.canvasMatte`, which the user can set to a light backdrop. The
    /// chips keep a fixed dark capsule and white text; the remaining stage text chooses black or
    /// white by the matte's luminance so both light and dark backdrops stay readable.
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
            return model.composeProgress.isEmpty ? Loc.t("合成中…") : model.composeProgress
        case .failed:
            return ""
        }
    }

    private var composeTitle: String {
        isComposing ? Loc.t("合成中…") : Loc.t("合成")
    }

    private static let legendText = Loc.t("红色：检测到的鬼影")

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
                    .background(PanoramaProbeHost(rowID: "hdrmerge.banner", label: banner))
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
            Text(Loc.t("低清预览"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.black.opacity(0.55)))
                .padding(12)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .background(PanoramaProbeHost(rowID: "hdrmerge.stage"))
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
                    .accessibilityIdentifier("hdrmerge.preview")
                    .background(PanoramaProbeHost(rowID: "hdrmerge.preview"))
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
                    Text(Loc.t("无法合成 HDR"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(stageForeground)
                    Text(message)
                        .font(.system(size: 12))
                        .foregroundStyle(stageForeground(0.78))
                    Text(Loc.t("请确认选中的 DNG 是同一场景、同一尺寸的包围曝光。"))
                        .font(.system(size: 11))
                        .foregroundStyle(stageForeground(0.58))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 36)
                .background(PanoramaProbeHost(rowID: "hdrmerge.failed",
                                              label: Loc.t("无法合成 HDR")))
            case .composing:
                Color.black.opacity(0.18)
            case .ready:
                EmptyView()
            }
        }
        .overlay(alignment: .bottomLeading) {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color.red)
                    .frame(width: 8, height: 8)
                Text(Self.legendText)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.9))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.black.opacity(0.5)))
            .padding(12)
            .background(PanoramaProbeHost(rowID: "hdrmerge.legend",
                                          label: Self.legendText))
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
            Picker("", selection: Binding(get: { model.deghost },
                                          set: { model.selectDeghost($0) })) {
                ForEach(0..<4, id: \.self) { index in
                    Text(Self.deghostTitles[index]).tag(Self.deghostLevels[index])
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 340)
            .disabled(!controlsEnabled)
            .accessibilityIdentifier("hdrmerge.deghost")
            .background(PanoramaProbeHost(rowID: "hdrmerge.deghost"))

            Spacer(minLength: 8)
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
                .accessibilityIdentifier("hdrmerge.status")
                .background(PanoramaProbeHost(rowID: "hdrmerge.status", label: infoText))
            Spacer(minLength: 0)
        }
        .frame(minHeight: 16, alignment: .leading)
    }

    private var actionRow: some View {
        HStack(spacing: 10) {
            Spacer(minLength: 0)
            Button(Loc.t("取消")) { onCancel() }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("hdrmerge.cancel")
                .background(PanoramaProbeHost(rowID: "hdrmerge.cancel",
                                              label: Loc.t("取消")))
            Button(composeTitle) { model.compose() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(model.phase != .ready)
                .frame(minWidth: 86)
                .accessibilityIdentifier("hdrmerge.compose")
                .background(PanoramaProbeHost(rowID: "hdrmerge.compose", label: composeTitle))
        }
    }

    private var footer: some View {
        Text(Loc.t("预览由降采样照片实时生成；红色标示当前去鬼影档位检测到的鬼影位置。合成结果是 16-bit 场景线性 DNG，写入照片库后可直接显影编辑。"))
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
