import Foundation
import CoreImage
import PhotonsLocalization

/// An editable copy of a placement. Each array in pieces is a rigid connected component.
public struct PanoramaPlacementLayout {
    public private(set) var origins: [CGPoint]
    public private(set) var pieces: [[Int]]
    public private(set) var needsManualReview: Bool
    public private(set) var narrowSeams: [PanoramaNarrowSeam]

    init(plan: PanoramaPlan) {
        origins = plan.origins
        pieces = plan.placementPieces.isEmpty ? [Array(plan.sources.indices)] : plan.placementPieces
        needsManualReview = !plan.isRegistered || plan.manuallyPlaced
        narrowSeams = plan.lowConfidenceSeams
    }

    public mutating func move(member: Int, by delta: CGSize) {
        guard delta != .zero, delta.width.isFinite, delta.height.isFinite,
              let group = pieces.first(where: { $0.contains(member) }) else { return }
        for i in group { origins[i].x += delta.width; origins[i].y += delta.height }
        narrowSeams.removeAll { group.contains($0.first[0]) != group.contains($0.second[0]) }
        needsManualReview = pieces.count > 1
    }

    mutating func join(_ a: Int, _ b: Int, correction: CGSize, seam: PanoramaNarrowSeam?) {
        guard let i = pieces.firstIndex(where: { $0.contains(a) }),
              let j = pieces.firstIndex(where: { $0.contains(b) }), i != j else { return }
        move(member: a, by: correction)
        let merged = (pieces[i] + pieces[j]).sorted()
        pieces.remove(at: max(i,j)); pieces.remove(at: min(i,j)); pieces.append(merged)
        pieces.sort { $0[0] < $1[0] }
        if let seam, !narrowSeams.contains(seam) { narrowSeams.append(seam) }
        needsManualReview = pieces.count > 1
    }
}

public final class PanoramaPlacementSession {
    private let plan: PanoramaPlan
    private let grays: [GrayRaster]
    private let scale: Double
    public let thumbnails: [CGImage]
    public let initial: PanoramaPlacementLayout
    public var sizes: [CGSize] { plan.sources.map(\.size) }
    public var narrowSeams: [PanoramaNarrowSeam] { plan.lowConfidenceSeams }

    public convenience init(urls: [URL], bindings: PanoramaAxisBindings, hints: [Int: PanoramaShiftPosition], sensor: SensorSize?,
                options: PanoramaOptions = .init(), previous: PanoramaPlan? = nil, cancellation: PanoramaCancellation = .init()) throws {
        let engine = PanoramaEngine()
        let prepared: PanoramaPlan
        if let previous, previous.lccState == nil, !previous.placementPieces.isEmpty,
           previous.options == options, previous.sources.map(\.url) == urls, previous.previewImages.count == urls.count {
            prepared = previous
        } else if bindings.isEmpty, let normal = try? engine.analyze(urls: urls, options: options, shiftHints: hints,
                sensorOverride: sensor, cancellation: cancellation), normal.warps == nil {
            prepared = normal
        } else {
            try cancellation.check()
            prepared = try engine.analyzeSources(urls: urls, options: options, shiftHints: hints, axisBindings: bindings,
            allowLowConfidence: true, preparePlacement: true, sensorOverride: sensor, cancellation: cancellation)
        }
        try self.init(prepared: prepared, cancellation: cancellation)
    }

    init(prepared: PanoramaPlan, cancellation: PanoramaCancellation = .init()) throws {
        let engine = PanoramaEngine()
        plan = prepared
        initial = PanoramaPlacementLayout(plan: prepared)
        let size = prepared.sources[0].size
        let ratio = min(prepared.previewScale, 768 / max(size.width,size.height))
        scale = ratio
        var images: [CGImage] = [], rasters: [GrayRaster] = []
        for (source,image) in zip(prepared.sources,prepared.previewImages) {
            try cancellation.check()
            let thumb = image.transformed(by: .init(scaleX: ratio/prepared.previewScale, y: ratio/prepared.previewScale))
            guard let cg = engine.context.createCGImage(thumb, from: thumb.extent, format: .RGBA8,
                                                        colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) else {
                throw PanoramaFailure(L10n.tr("panorama.place.previewError"))
            }
            images.append(cg)
            rasters.append(PanoramaRaster(image: image, context: engine.context,
                width: max(2,Int((source.size.width*ratio).rounded())), height: max(2,Int((source.size.height*ratio).rounded()))).gray)
        }
        thumbnails = images
        grays = rasters
    }

    /// Look for the nearest image-supported displacement around the released position.
    /// All tolerances enter in native canvas pixels, independent of the UI zoom.
    public func snap(_ layout: PanoramaPlacementLayout, moving member: Int, radius: Double,
                     cancellation: PanoramaCancellation = .init()) throws -> PanoramaPlacementLayout? {
        guard radius.isFinite, radius > 0, let moving = layout.pieces.first(where: { $0.contains(member) }) else { return nil }
        var best: (peer: Int, delta: CGSize, distance: Double, seam: PanoramaNarrowSeam?)?
        func consider(_ a: Int, _ b: Int, _ offset: CGPoint, seam: PanoramaNarrowSeam? = nil) {
            let delta = CGSize(width: layout.origins[b].x+offset.x-layout.origins[a].x,
                               height: layout.origins[b].y+offset.y-layout.origins[a].y)
            let distance = hypot(delta.width,delta.height)
            if distance <= radius, distance < (best?.distance ?? .infinity) { best = (b,delta,distance,seam) }
        }
        for a in moving { for b in layout.origins.indices where !moving.contains(b) {
            try cancellation.check()
            let baseline = CGPoint(x: plan.origins[a].x-plan.origins[b].x, y: plan.origins[a].y-plan.origins[b].y)
            if let seam = plan.lowConfidenceSeams.first(where: {
                ($0.first.contains(a) && $0.second.contains(b)) || ($0.second.contains(a) && $0.first.contains(b))
            }) { consider(a,b,baseline,seam:seam) }
            let target = CGPoint(x: (layout.origins[a].x-layout.origins[b].x)*scale, y: (layout.origins[a].y-layout.origins[b].y)*scale)
            let ga = grays[a], gb = grays[b]
            let visible = CGRect(x: 0,y: 0,width: gb.width,height: gb.height).insetBy(dx: -radius*scale, dy: -radius*scale)
            guard visible.intersects(CGRect(origin: target, size: CGSize(width:ga.width,height:ga.height))) else { continue }
            let hint = PanoramaShiftPosition(x: target.x, y: target.y)
            if let m = try TranslationRegistration.verifiedOverlap(gb,ga,distributed:true,expected:hint,
                radius: radius*scale,cancellation:cancellation), m.score > 0.8 {
                let bounds = m.anchors.reduce(CGRect.null) { $0.union(CGRect(origin:$1,size:.zero)) }
                if bounds.width >= 20 && bounds.height >= 12 {
                    consider(a,b,CGPoint(x:m.offset.x/scale,y:m.offset.y/scale))
                }
            }
        }}
        guard let best else { return nil }
        var copy = layout
        copy.join(member,best.peer,correction:best.delta,seam:best.seam)
        return copy
    }

    public func apply(_ layout: PanoramaPlacementLayout, acceptManual: Bool = false,
                      cancellation: PanoramaCancellation = .init()) throws -> PanoramaPlan {
        guard !layout.needsManualReview || acceptManual else { throw PanoramaFailure(L10n.tr("panorama.place.manualReview")) }
        guard layout.origins.count == plan.sources.count, layout.origins.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else {
            throw PanoramaFailure(L10n.tr("panorama.invalidPerspectiveGeometry"))
        }
        let box = zip(layout.origins, sizes).reduce(CGRect.null) { $0.union(CGRect(origin:$1.0, size:$1.1)) }.integral
        guard box.width * box.height < 600_000_000 else { throw PanoramaFailure(L10n.tr("04fcf0f7a641")) }
        var final = plan
        final.origins = layout.origins.map { CGPoint(x:$0.x-box.minX,y:$0.y-box.minY) }
        final.size = box.size
        final.isRegistered = true
        final.manuallyPlaced = layout.needsManualReview
        final.lowConfidenceSeams = layout.narrowSeams
        final.placementPieces = layout.pieces
        return try PanoramaEngine().update(final,options:final.options,cancellation:cancellation)
    }
}
