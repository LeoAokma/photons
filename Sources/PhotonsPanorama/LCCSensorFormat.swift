import Foundation
import PhotonsLocalization

public struct LCCSensorFormat: Equatable, Sendable {
    public enum Choice: Int, CaseIterable, Sendable { case automatic, medium44, medium54, fullFrame, custom }
    public var choice: Choice = .automatic
    public var width = 43.8
    public var height = 32.9
    public init() {}
    public var valid: Bool {
        choice != .custom || (width > 0 && height > 0 && width < 100 && height < 100)
    }

    public func sensor(recorded: SensorSize?, pixels: CGSize) -> SensorSize? {
        guard valid else { return nil }
        let w: Double, h: Double, name: String
        switch choice {
        case .medium44: (w,h,name) = (43.8,32.9,L10n.tr("fe1ba1e1b306"))
        case .medium54: (w,h,name) = (54,40,L10n.tr("288f3856c6ea"))
        case .fullFrame: (w,h,name) = (36,24,L10n.tr("749c9afbfd71"))
        case .custom: (w,h,name) = (width,height,L10n.tr("4eafa9e925b3"))
        case .automatic: return recorded
        }
        let swap = (pixels.height > pixels.width) != (h > w)
        return SensorSize(width:swap ? h : w,height:swap ? w : h,source:name)
    }

    public func applying(to source: PanoramaSource) -> PanoramaSource {
        source.withSensor(sensor(recorded:source.sensor,pixels:source.size))
    }

    public func applying(to original: PanoramaManifest) -> PanoramaManifest {
        guard choice != .automatic else { return original }
        var copy = original
        for i in copy.frames.indices {
            let frame = original.frames[i]
            let rect = frame.sensorRect ?? frame.rect
            let pixels = CGSize(width: rect.width * original.canvas.width, height: rect.height * original.canvas.height)
            copy.frames[i].sensor = sensor(recorded: frame.sensor, pixels: pixels)
        }
        return copy
    }
}
