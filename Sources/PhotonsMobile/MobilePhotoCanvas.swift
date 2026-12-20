#if os(iOS)
import PhotonsWorkspaceUI
import PhotonsLocalization
import SwiftUI
import UIKit
import PhotonsCore

struct MobileDetailRequest: Equatable, Sendable {
    /// Top-left normalized coordinates in the edited output, not the original sensor frame.
    var rect: CGRect
    var scale: Double
}
struct MobileDetailFrame: @unchecked Sendable {
    var image: CGImage
    var rect: CGRect
    /// Decoded pixels per original source pixel, independent of the canvas zoom factor.
    var resolutionScale: Double = 1
}

/// Percentages refer to image pixels per physical display pixel. Fit is a separate mode,
/// even when a small photograph's Fit scale happens to exceed 100%.
enum MobileZoomGeometry {
    static func fit(pixels: CGSize, viewport: CGSize, screenScale: CGFloat) -> CGFloat {
        min(viewport.width / max(1,pixels.width),viewport.height / max(1,pixels.height)) * screenScale
    }
    static func validPercent(_ text: String) -> Double? {
        PhotoZoomTarget.scale(percent: text)
    }
}

struct MobilePhotoCanvas: View {
    @Environment(\.locale) private var interfaceLocale
    let image: CGImage
    let hdr: Bool
    let identity: String
    var accessibilityID = "photo-canvas"
    var fullSize: CGSize? = nil
    var detail: MobileDetailFrame? = nil
    var detailStatus = ""
    var original: CGImage? = nil
    var originalDetail: MobileDetailFrame? = nil
    @State private var split: CGFloat = 0.5
    var onViewportChange: (MobileDetailRequest?) -> Void = { _ in }
    var onNavigate: (Int) -> Void = { _ in }
    var guide: GuidedTour? = nil
    @AppStorage("photons.mobile.zoomTarget") private var zoomTarget = 1.0
    @State private var command = MobileZoomCommand()
    @State private var isFit = true
    @State private var actualScale = 1.0
    @State private var custom = false
    @State private var customText = "100"
    var body: some View {
        let _ = interfaceLocale // Rebuild plain translated strings on live language changes.
        ZStack(alignment: .topTrailing) {
            MobilePhotoViewport(image: image,hdr: hdr,identity: identity,
                pixels: fullSize ?? CGSize(width: image.width,height: image.height), detail: detail,
                original: original,originalDetail: originalDetail,split: split,
                target: zoomTarget,command: command,onViewportChange: onViewportChange,
                onNavigate: onNavigate,onZoom: { scale,fit in actualScale = scale; isFit = fit })
                .accessibilityIdentifier(accessibilityID)
            if original != nil {
                MobileComparisonDivider(split: $split)
                    .onDisappear { split = 0.5 }
            }
            VStack(alignment: .trailing,spacing: 6) {
                HStack(spacing: 12) {
                    Text(isFit ? L10n.tr("53c9aca4b68c") : String(format: "%.0f%%",actualScale * 100))
                        .monospacedDigit().accessibilityIdentifier("zoom-state")
                    Button(L10n.tr("53c9aca4b68c")) { command = .init(scale: nil) }.accessibilityIdentifier("zoom-fit")
                    Menu {
                        ForEach(PhotoZoomTarget.presets,id: \.self) { value in
                            Button(String(format: "%.0f%%",value * 100)) { choose(value) }
                        }
                        Button(L10n.tr("ipad.c4e69d543a44")) { customText = String(format: "%.0f",zoomTarget * 100); custom = true }
                    } label: { Text(String(format: "↔ %.0f%%",zoomTarget * 100)) }
                    .accessibilityIdentifier("zoom-options").accessibilityLabel(L10n.tr("ipad.f8308849679f"))
                }.font(.caption).padding(10).background(.ultraThinMaterial,in: Capsule())
                    .tourTarget("workspace.zoom",in: guide)
                if !detailStatus.isEmpty { Text(detailStatus).accessibilityIdentifier("detail-status").font(.caption2).padding(6).background(.ultraThinMaterial,in: RoundedRectangle(cornerRadius: 6)) }
            }.padding(8)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("\(accessibilityID)-container")
        .sheet(isPresented: $custom) {
            NavigationStack {
                Form {
                    TextField(L10n.tr("ipad.6211faaf785b"),text: $customText)
                        .keyboardType(.decimalPad).accessibilityIdentifier("zoom-custom-input")
                    Text(L10n.tr("ipad.3e8fb0033f67")).font(.caption).foregroundStyle(.secondary)
                }.navigationTitle(L10n.tr("ipad.689b97e52438")).navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button(L10n.tr("cameraBodies.cancel")) { custom = false } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button(L10n.tr("63c73c4730f4")) {
                                if let value = MobileZoomGeometry.validPercent(customText) { choose(value); custom = false }
                            }.disabled(MobileZoomGeometry.validPercent(customText) == nil)
                                .accessibilityIdentifier("zoom-custom-apply")
                        }
                    }
            }.presentationDetents([.medium,.large]).preferredColorScheme(.dark)
        }
    }
    private func choose(_ value: Double) {
        zoomTarget = value
        if !isFit { command = .init(scale: value) }
    }
}

/// Keep the divider in viewport coordinates. Panning or zooming moves both
/// photographs under it, and dragging the handle only changes the clip.
private struct MobileComparisonDivider: View {
    @Binding var split: CGFloat
    private func move(to fraction: CGFloat) { split = min(0.95,max(0.05,fraction)) }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let x = size.width * split
            Rectangle().fill(.white).frame(width: 1.5)
                .shadow(color: .black.opacity(0.8),radius: 1)
                .position(x: x,y: size.height / 2).allowsHitTesting(false)
            Image(systemName: "arrow.left.and.right")
                .font(.callout.weight(.semibold)).foregroundStyle(.white)
                .frame(width: 36,height: 36).background(.black.opacity(0.7),in: Circle())
                .overlay(Circle().stroke(.white,lineWidth: 1))
                .frame(width: 44,height: 44).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 1,coordinateSpace: .named("photo-comparison-space"))
                    .onChanged { value in move(to: value.location.x / max(1,size.width)) })
                .accessibilityLabel(L10n.tr("comparison.label"))
                .accessibilityValue(String(format: "%.0f%%", Double(split) * 100))
                .accessibilityIdentifier("photo-comparison-divider")
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: move(to: split + 0.05)
                    case .decrement: move(to: split - 0.05)
                    @unknown default: break
                    }
                }
                .position(x: x,y: size.height / 2)
        }
        .coordinateSpace(name: "photo-comparison-space")
    }
}

private struct MobileZoomCommand: Equatable {
    var id = UUID()
    var scale: Double? = nil
}
private struct MobilePhotoViewport: UIViewRepresentable {
    let image: CGImage
    let hdr: Bool
    let identity: String
    let pixels: CGSize
    let detail: MobileDetailFrame?
    let original: CGImage?
    let originalDetail: MobileDetailFrame?
    let split: CGFloat
    let target: Double
    let command: MobileZoomCommand
    let onViewportChange: (MobileDetailRequest?) -> Void
    let onNavigate: (Int) -> Void
    let onZoom: (Double,Bool) -> Void
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> MobilePhotoScrollView {
        let scroll = MobilePhotoScrollView()
        scroll.backgroundColor = .clear; scroll.delegate = context.coordinator
        scroll.showsHorizontalScrollIndicator = false; scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never; scroll.bouncesZoom = true
        scroll.addSubview(context.coordinator.imageView)
        context.coordinator.imageView.addSubview(context.coordinator.detailView)
        context.coordinator.detailView.isHidden = true
        let tap = UITapGestureRecognizer(target: context.coordinator,action: #selector(Coordinator.doubleTap(_:)))
        tap.numberOfTapsRequired = 2; scroll.addGestureRecognizer(tap)
        for direction: UISwipeGestureRecognizer.Direction in [.left,.right] {
            let swipe = UISwipeGestureRecognizer(target: context.coordinator,action: #selector(Coordinator.swipe(_:)))
            swipe.direction = direction; swipe.delegate = context.coordinator
            scroll.addGestureRecognizer(swipe); scroll.panGestureRecognizer.require(toFail: swipe)
        }
        scroll.onLayout = { [weak scroll, weak coordinator = context.coordinator] in
            if let scroll { coordinator?.layout(scroll) }
        }
        return scroll
    }
    func updateUIView(_ scroll: MobilePhotoScrollView,context: Context) {
        let c = context.coordinator
        c.onViewportChange = onViewportChange; c.onNavigate = onNavigate; c.onZoom = onZoom
        c.target = min(8,max(0.1,target)); c.hdr = hdr
        let reset = c.identity != identity || c.pixels != pixels
        c.identity = identity; c.pixels = pixels
        c.imageView.present(image,hdr: hdr)
        scroll.hdr = hdr; scroll.updateDisplayNotice()
        if reset { c.needsReset = true; c.detailView.isHidden = true }
        c.layout(scroll)
        if c.lastCommand != command { c.lastCommand = command; c.setZoom(command.scale,scroll: scroll,animated: false) }
        c.showDetail(detail,on: c.detailView)
        c.showOriginal(original,detail: originalDetail,split: split,in: scroll)
    }
    final class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        let imageView = MobilePreviewSurface(), detailView = MobilePreviewSurface()
        private var comparison: ComparisonLayer?
        private var split: CGFloat = 0.5
        var identity = "", pixels = CGSize.zero, target = 1.0, hdr = false
        var fitScale: CGFloat = 1, lastBounds = CGSize.zero, needsReset = true, layingOut = false
        var lastCommand: MobileZoomCommand?
        var lastRequest: MobileDetailRequest?
        var onViewportChange: (MobileDetailRequest?) -> Void = { _ in }
        var onNavigate: (Int) -> Void = { _ in }
        var onZoom: (Double,Bool) -> Void = { _,_ in }
        @MainActor private final class ComparisonLayer {
            let clip = UIView()
            let image = MobilePreviewSurface()
            let detail = MobilePreviewSurface()
            init() {
                clip.clipsToBounds = true
                clip.isUserInteractionEnabled = false
                clip.addSubview(image)
                clip.addSubview(detail)
            }
        }

        func showDetail(_ detail: MobileDetailFrame?,on surface: MobilePreviewSurface) {
            guard let detail else { surface.isHidden = true; surface.clearImage(); return }
            let size = imageView.bounds.size
            surface.present(detail.image,hdr: hdr)
            surface.frame = CGRect(x: detail.rect.minX * size.width,y: detail.rect.minY * size.height,
                                   width: detail.rect.width * size.width,height: detail.rect.height * size.height)
            surface.isHidden = false
        }

        func showOriginal(_ original: CGImage?,detail: MobileDetailFrame?,split: CGFloat,in scroll: UIScrollView) {
            guard let original else {
                comparison?.clip.removeFromSuperview()
                comparison = nil
                return
            }
            let layer = comparison ?? ComparisonLayer()
            if comparison == nil {
                comparison = layer
                // Above the edited detail so it cannot bleed onto the original side.
                imageView.addSubview(layer.clip)
            }
            self.split = split
            layer.image.present(original,hdr: hdr)
            showDetail(detail,on: layer.detail)
            updateClip(scroll)
        }

        private func updateClip(_ scroll: UIScrollView) {
            guard let comparison else { return }
            let bounds = scroll.bounds
            let point = CGPoint(x: bounds.minX + split * bounds.width,y: bounds.midY)
            let x = scroll.convert(point,to: imageView).x
            let size = imageView.bounds.size
            comparison.clip.frame = CGRect(x: 0,y: 0,width: min(size.width,max(0,x)),height: size.height)
            comparison.image.frame = imageView.bounds
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
        func isFit(_ scroll: UIScrollView) -> Bool { abs(scroll.zoomScale - fitScale) < 0.005 }
        func layout(_ scroll: UIScrollView) {
            guard !layingOut, scroll.bounds.width > 0, scroll.bounds.height > 0, pixels.width > 0 else { return }
            layingOut = true; defer { layingOut = false }
            let bounds = scroll.bounds.size, screenScale = scroll.window?.screen.scale ?? 2
            if needsReset || bounds != lastBounds {
                let wasFit = needsReset || isFit(scroll), oldScale = scroll.zoomScale
                scroll.minimumZoomScale = 0.01; scroll.maximumZoomScale = 100
                scroll.setZoomScale(1,animated: false)
                imageView.frame = CGRect(origin: .zero,size: CGSize(width: pixels.width / screenScale,height: pixels.height / screenScale))
                fitScale = MobileZoomGeometry.fit(pixels: pixels,viewport: bounds,screenScale: screenScale)
                scroll.minimumZoomScale = min(0.1,fitScale); scroll.maximumZoomScale = max(8,fitScale)
                scroll.setZoomScale(wasFit ? fitScale : oldScale,animated: false)
                lastBounds = bounds; needsReset = false
                if wasFit { scroll.contentOffset = .zero }
            }
            center(scroll); publish(scroll)
        }
        func center(_ scroll: UIScrollView) {
            let size = imageView.frame.size
            scroll.contentInset = UIEdgeInsets(top: max(0,(scroll.bounds.height-size.height)/2),left: max(0,(scroll.bounds.width-size.width)/2),bottom: 0,right: 0)
        }
        func setZoom(_ value: Double?,scroll: UIScrollView,animated: Bool) {
            guard !needsReset else { return }
            let scale = value.map { CGFloat(min(8,max(0.1,$0))) } ?? fitScale
            let center = scroll.convert(CGPoint(x: scroll.bounds.midX,y: scroll.bounds.midY),to: imageView)
            let rect = CGRect(x: center.x - scroll.bounds.width / scale / 2,y: center.y - scroll.bounds.height / scale / 2,
                              width: scroll.bounds.width / scale,height: scroll.bounds.height / scale)
            scroll.zoom(to: rect,animated: animated)
            if !animated { self.center(scroll); publish(scroll) }
        }
        @objc func doubleTap(_ tap: UITapGestureRecognizer) {
            guard let scroll = tap.view as? UIScrollView else { return }
            if !isFit(scroll) { setZoom(nil,scroll: scroll,animated: true); return }
            let center = tap.location(in: imageView), scale = CGFloat(target)
            scroll.zoom(to: CGRect(x: center.x-scroll.bounds.width/scale/2,y: center.y-scroll.bounds.height/scale/2,
                                   width: scroll.bounds.width/scale,height: scroll.bounds.height/scale),animated: true)
        }
        @objc func swipe(_ gesture: UISwipeGestureRecognizer) { onNavigate(gesture.direction == .left ? 1 : -1) }
        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let scroll = gesture.view as? UIScrollView else { return false }; return isFit(scroll)
        }
        func scrollViewDidZoom(_ scroll: UIScrollView) { if !layingOut { center(scroll); publish(scroll) } }
        func scrollViewDidScroll(_ scroll: UIScrollView) { if !layingOut { publish(scroll) } }
        func scrollViewDidEndZooming(_ scroll: UIScrollView,with view: UIView?,atScale scale: CGFloat) { publish(scroll) }
        func publish(_ scroll: UIScrollView) {
            guard !needsReset else { return }
            updateClip(scroll)
            let fit = isFit(scroll), scale = Double(scroll.zoomScale)
            let visible = scroll.convert(scroll.bounds,to: imageView).intersection(imageView.bounds)
            var request: MobileDetailRequest?
            if !fit && !visible.isNull && !visible.isEmpty {
                let size = imageView.bounds.size
                request = MobileDetailRequest(rect: CGRect(x: visible.minX/size.width,y: visible.minY/size.height,width: visible.width/size.width,height: visible.height/size.height),scale: min(1,scale))
            }
            let changed = request != lastRequest; lastRequest = request
            // UIKit layout can run during a SwiftUI update; publish on the next main turn.
            DispatchQueue.main.async { [weak self] in
                self?.onZoom(scale,fit)
                if changed { self?.onViewportChange(request) }
            }
        }
    }
}
#endif
