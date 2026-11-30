import CoreGraphics
import Foundation

/// Frame indices and geometric overlap measured across the short dimension of the two strips.
public struct PanoramaNarrowSeam: Codable, Equatable, Sendable {
    public let first: [Int]
    public let second: [Int]
    public let overlapFraction: Double
}

/// Register opposite margins at fine-preview resolution when two completed strips overlap by
/// only a few percent. A repeat on one fence, sign or board cannot by itself connect the strips.
enum PanoramaStripOverlap {
    private struct Region {
        let raster: GrayRaster
        let origin: CGPoint
    }

    private struct Candidate {
        let source: Int
        let destination: Int
        let offset: CGPoint
        let score: Double
    }

    static func match(_ a: GrayRaster, _ b: GrayRaster, axis: PanoramaAxisBindings.Axis,
                      expected: PanoramaShiftPosition, radius: Double,
                      cancellation: PanoramaCancellation) throws -> (offset: CGPoint, score: Double)? {
        var candidates: [Candidate] = []
        for trailing in [false, true] {
            let source = regions(a, axis: axis, trailing: trailing)
            let destination = regions(b, axis: axis, trailing: !trailing)
            for (i, left) in source.enumerated() { for (j, right) in destination.enumerated() {
                try cancellation.check()
                let dx = right.origin.x - left.origin.x, dy = right.origin.y - left.origin.y
                let hint = PanoramaShiftPosition(x: expected.x.map { $0 + dx }, y: expected.y.map { $0 + dy })
                guard let m = try TranslationRegistration.align(left.raster, right.raster, expected: hint,
                                                                 radius: radius, cancellation: cancellation),
                      m.inliers >= 12, m.score > 0.8 else { continue }
                let bounds = m.anchors.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
                let along = axis == .row ? bounds.width : bounds.height
                let across = axis == .row ? bounds.height : bounds.width
                guard along >= 64, across >= 8,
                      TranslationRegistration.correlation(left.raster, right.raster, offset: m.offset) > 0.7 else { continue }
                let offset = CGPoint(x: m.offset.x - dx, y: m.offset.y - dy)
                candidates.append(Candidate(source: i, destination: j, offset: offset, score: m.score))
            }}
        }
        guard let best = candidates.max(by: { $0.score < $1.score }),
              candidates.contains(where: { $0.source != best.source && $0.destination != best.destination }),
              candidates.allSatisfy({ hypot($0.offset.x - best.offset.x, $0.offset.y - best.offset.y) <= 4 }) else { return nil }
        return (best.offset, best.score)
    }

    private static func regions(_ image: GrayRaster, axis: PanoramaAxisBindings.Axis, trailing: Bool) -> [Region] {
        let horizontal = axis == .row
        let length = horizontal ? image.width : image.height
        let thickness = horizontal ? image.height : image.width
        // This budget is spent on border features only. Keep the two margins disjoint.
        let depth = min(96, thickness / 2)
        let count = min(3, length / 96)
        guard depth >= 32, count >= 2 else { return [] }
        let margin = trailing ? thickness - depth : 0
        return (0..<count).map { i in
            let lo = i*length/count, hi = (i+1)*length/count
            let x = horizontal ? lo : margin, y = horizontal ? margin : lo
            let w = horizontal ? hi-lo : depth, h = horizontal ? depth : hi-lo
            var pixels: [Double] = []
            pixels.reserveCapacity(w*h)
            for v in y..<(y+h) {
                let start = v*image.width+x
                pixels.append(contentsOf: image.values[start..<(start+w)])
            }
            return Region(raster: GrayRaster(width: w, height: h, values: pixels),
                          origin: CGPoint(x: x, y: y))
        }
    }
}
