import Foundation
import PhotonsLocalization

public struct LCCSensorFormat: Equatable, Sendable {
    public enum Choice: Int, CaseIterable, Sendable {
        case automatic, medium44, iq4_150, fullFrame, custom
        case iq4_150Achromatic, iq4_100Tri, iq3_100, iq3_100Achromatic, iq3_100Tri, iq3_80, iq3_60
        case iq280, iq260, iq260Achromatic, iq1_100, iq180, iq160, p65Plus
        case credo80, credo80WS, credo60, credo60WS, aptus12, aptus12R, dm80
        case h6d100, h6d400, h5d60, h4d60, afi12

        @available(*, deprecated, renamed: "iq4_150")
        public static var medium54: Self { .iq4_150 }
    }
    public var choice: Choice = .automatic
    public var nativePanorama = false
    public var sensorLongEdgePixels: Int?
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
        case .fullFrame: (w,h,name) = (36,24,L10n.tr("749c9afbfd71"))
        case .custom: (w,h,name) = (width,height,L10n.tr("4eafa9e925b3"))
        case .automatic: return recorded
        default:
            guard let back = DigitalBack.all.first(where: { $0.id == choice }) else { return nil }
            (w, h, name) = (back.width, back.height, back.title)
        }
        let swap = (pixels.height > pixels.width) != (h > w)
        return SensorSize(width:swap ? h : w,height:swap ? w : h,source:name)
    }

    public mutating func configure(for source: PanoramaSource, embedded: PanoramaManifest?) {
        nativePanorama = embedded.map { $0.frames.contains { $0.sensor == nil } } ?? source.suggestsNativePanorama
        sensorLongEdgePixels = source.nativeSensorLongEdge
    }

    public func nativeFootprint(pixels: CGSize, sensor: SensorSize?) -> CGSize? {
        guard let sensor, let edge=sensorLongEdgePixels, edge > 0, edge <= 1_000_000,
              pixels.width > 0, pixels.height > 0 else {return nil}
        let pitch=max(sensor.width,sensor.height)/Double(edge)
        return CGSize(width:pixels.width*pitch,height:pixels.height*pitch)
    }

    public func needsGeometry(source: PanoramaSource, embedded: PanoramaManifest?) -> Bool {
        guard nativePanorama else {return false}
        let back = sensor(recorded:embedded?.frames.compactMap(\.sensor).first ?? source.sensor,pixels:source.size)
        return nativeFootprint(pixels:source.size,sensor:back) == nil
    }

    public func geometry(source: PanoramaSource, embedded: PanoramaManifest?,
                         body: PanoramaCameraBody, orientation: PanoramaBodyOrientation) -> PanoramaManifest? {
        if let embedded {
            var copy=applying(to:embedded)
            copy.cameraBody=body;copy.bodyOrientation=orientation
            if nativePanorama {
                for i in copy.frames.indices where embedded.frames[i].sensor == nil {
                    let rect=copy.frames[i].sensorRect ?? copy.frames[i].rect
                    let pixels=CGSize(width:rect.width*copy.canvas.width,height:rect.height*copy.canvas.height)
                    let back=sensor(recorded:source.sensor ?? embedded.frames.compactMap(\.sensor).first,pixels:pixels)
                    guard let footprint=nativeFootprint(pixels:pixels,sensor:back) else {return nil}
                    copy.frames[i].sensor=back; copy.frames[i].nativeFootprintMM=footprint
                }
            }
            return copy
        }
        if !nativePanorama {
            // A resized full-frame TIFF covers the same area of the sensor. A different
            // aspect ratio needs crop/placement metadata to recover its optical coordinates.
            guard source.isRenderedRGBTIFF, let back = sensor(recorded: source.sensor, pixels: source.size),
                  abs((source.size.width / source.size.height) / (back.width / back.height) - 1) < 0.01 else { return nil }
            return .init(rendered: source, sensor: back, orientation: orientation, body: body)
        }
        // A portrait-shaped stitch may have been captured with a landscape back.
        let back = sensor(recorded:source.sensor,pixels:source.orientation >= 5 ? CGSize(width:1,height:2) : CGSize(width:2,height:1))
        guard let back, let footprint=nativeFootprint(pixels:source.size,sensor:back) else {return nil}
        return .init(rendered:source,sensor:back,footprint:footprint,orientation:orientation,body:body)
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
