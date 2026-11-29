import CoreGraphics
import Foundation
import PhotonsLocalization

/// Match the constrained runs first, then register their composite previews. All offsets here
/// are in fine preview pixels; the final plan still addresses each original RAW independently.
enum PanoramaSliceRegistration {
    typealias Edge = TranslationRegistration.Edge
    private struct Slice {
        let anchor: Int
        let origin: CGPoint // upper-left of the matching raster relative to its anchor frame
        let coarse: GrayRaster
        let fine: GrayRaster
    }
    struct Result { let origins: [CGPoint]; let scores: [Double] }

    static func solve(fine: [GrayRaster], coarse: [GrayRaster], positions: [Int: PanoramaShiftPosition],
                      pixelsPerMM: CGSize?, bindings: PanoramaAxisBindings, cancellation: PanoramaCancellation,
                      progress: PanoramaEngine.Progress) throws -> Result {
        let frames = Array(fine.indices)
        guard (bindings.rows + bindings.columns).joined().allSatisfy(frames.indices.contains) else {
            throw PanoramaFailure(L10n.tr("panorama.bind.invalid"))
        }
        let rowLinks = bindings.rows.reduce(0) { $0 + $1.count - 1 }
        let columnLinks = bindings.columns.reduce(0) { $0 + $1.count - 1 }
        let axis: PanoramaAxisBindings.Axis = rowLinks >= columnLinks ? .row : .column
        let groups = bindings.groups(on: axis)
        let row = bindings.labels(on: .row, count: frames.count)
        let column = bindings.labels(on: .column, count: frames.count)
        func expected(_ a: Int, _ b: Int) -> PanoramaShiftPosition {
            let delta = pixelsPerMM.flatMap { scale in positions[a].flatMap { pa in positions[b]?.difference(from: pa, pixelsPerMM: scale) } }
            return .init(x: column[a] == column[b] ? 0 : delta?.x, y: row[a] == row[b] ? 0 : delta?.y)
        }
        let radius = max(4, max(pixelsPerMM?.width ?? 0, pixelsPerMM?.height ?? 0) * 1.5)
        func single(_ i: Int) -> Slice { Slice(anchor: i, origin: .zero, coarse: coarse[i], fine: fine[i]) }
        var internalEdges: [Edge] = []
        for group in groups {
            progress(L10n.tr("panorama.bind.matchGroup", numbers(group)))
            for (k, a) in group.enumerated() { for b in group.dropFirst(k+1) {
                try cancellation.check()
                if let e = try match(single(a), single(b), expected: expected(a,b), radius: radius, cancellation: cancellation) {
                    let along = axis == .row ? e.offset.x : e.offset.y
                    let across = axis == .row ? e.offset.y : e.offset.x
                    // A small sensor-to-stage roll appears as transverse pixel motion within a run.
                    if abs(across) <= 3 + abs(along) * 0.05 { internalEdges.append(e) }
                }
            }}
        }
        let slopes = internalEdges.compactMap { e -> Double? in
            let v = e.offset
            let along = axis == .row ? v.x : v.y
            guard abs(along) > 32 else { return nil }
            return (axis == .row ? v.y : -v.x) / along
        }
        let angle = atan(median(slopes))
        if groups.count == 1, groups[0].count == frames.count,
           let origins = fit(frames, edges: internalEdges, columns: column, rows: row, angle: angle),
           !internalEdges.isEmpty {
            return result(frames, origins: origins, edges: internalEdges)
        }
        var edges: [Edge] = [], slices: [Slice] = []
        let grouped = Set(groups.joined())
        for group in groups {
            let measured = internalEdges.filter { group.contains($0.a) && group.contains($0.b) }
            if let local = fit(group, edges: measured, columns: column, rows: row, angle: angle),
               let slice = try composite(group, origins: local, fine: fine, axis: axis, cancellation: cancellation) {
                slices.append(slice)
                edges += measured
            } else {
                // Another strip can supply an overlap that is missing inside this group.
                slices += group.map(single)
            }
        }
        slices += frames.filter { !grouped.contains($0) }.map(single)
        for (i, a) in slices.enumerated() { for (j, b) in slices.enumerated() where j > i {
            try cancellation.check()
            progress(L10n.tr("panorama.bind.matchSlice", String(i + 1), String(j + 1), String(slices.count)))
            if let e = try match(a, b, expected: expected(a.anchor,b.anchor), radius: radius, cancellation: cancellation) {
                edges.append(e)
            }
        }}
        guard !edges.isEmpty, let origins = fit(frames, edges: edges, columns: column, rows: row, angle: angle) else {
            throw PanoramaFailure(L10n.tr("panorama.bind.insufficient"))
        }
        return result(frames, origins: origins, edges: edges)
    }

    private static func result(_ frames: [Int], origins: [CGPoint], edges: [Edge]) -> Result {
        let scores = frames.map { i in edges.filter { $0.a == i || $0.b == i }.map(\.score).max() ?? 0 }
        return Result(origins: origins, scores: scores)
    }

    private static func numbers(_ group: [Int]) -> String { group.map { String($0 + 1) }.joined(separator: ", ") }

    private static func match(_ a: Slice, _ b: Slice, expected: PanoramaShiftPosition, radius: Double,
                              cancellation: PanoramaCancellation) throws -> Edge? {
        let dx = b.origin.x - a.origin.x, dy = b.origin.y - a.origin.y
        let sx = Double(a.coarse.width) / Double(a.fine.width), sy = Double(a.coarse.height) / Double(a.fine.height)
        let hint = PanoramaShiftPosition(x: expected.x.map { ($0 + dx) * sx }, y: expected.y.map { ($0 + dy) * sy })
        guard let m = try TranslationRegistration.align(a.coarse, b.coarse, expected: hint, radius: radius * max(sx,sy),
                                                        cancellation: cancellation) else { return nil }
        let start = CGPoint(x: m.offset.x / sx, y: m.offset.y / sy)
        let anchors = m.anchors.map { CGPoint(x: $0.x / sx, y: $0.y / sy) }
        let refined = TranslationRegistration.refine(a.fine, b.fine, offset: start, radius: 2, anchors: anchors)
        guard refined.score > 0.7 else { return nil }
        return Edge(a: a.anchor, b: b.anchor, offset: CGPoint(x: refined.offset.x-dx, y: refined.offset.y-dy), score: refined.score)
    }

    /// Fit each mechanical axis with one coordinate per bound group. The common roll converts
    /// mechanical X/Y into raster X/Y without sacrificing real overlap along a slightly tilted rail.
    private static func fit(_ frames: [Int], edges: [Edge], columns: [Int], rows: [Int], angle: Double) -> [CGPoint]? {
        let c = cos(angle), s = sin(angle)
        func coordinates(_ labels: [Int], component: (CGPoint) -> Double) -> [Double]? {
            let ids = frames.map { labels[$0] }
            let free = Set(ids).subtracting([ids[0]]).sorted()
            if free.isEmpty { return Array(repeating: 0, count: ids.count) }
            let index = Dictionary(uniqueKeysWithValues: free.enumerated().map { ($1, $0) })
            var system: [[Double]] = [], values: [Double] = []
            for e in edges where labels[e.a] != labels[e.b] {
                var row = Array(repeating: 0.0, count: free.count)
                let weight = sqrt(e.score)
                if let i = index[labels[e.a]] { row[i] = -weight }
                if let i = index[labels[e.b]] { row[i] = weight }
                system.append(row); values.append(weight * component(e.offset))
            }
            guard let solution = leastSquares(system, values) else { return nil }
            return ids.map { index[$0].map { solution[$0] } ?? 0 }
        }
        guard let x = coordinates(columns, component: { c*$0.x + s*$0.y }),
              let y = coordinates(rows, component: { -s*$0.x + c*$0.y }) else { return nil }
        let origins = zip(x,y).map { CGPoint(x: c*$0 - s*$1, y: s*$0 + c*$1) }
        let byFrame = Dictionary(uniqueKeysWithValues: zip(frames,origins))
        for edge in edges {
            let a = byFrame[edge.a]!, b = byFrame[edge.b]!
            if hypot(b.x-a.x-edge.offset.x, b.y-a.y-edge.offset.y) > 3 { return nil }
        }
        return origins
    }

    /// Keep the fully covered band across a run: no blank canvas boundaries become features.
    private static func composite(_ group: [Int], origins: [CGPoint], fine: [GrayRaster],
                                  axis: PanoramaAxisBindings.Axis, cancellation: PanoramaCancellation) throws -> Slice? {
        let rects = zip(group, origins).map { i, origin in
            CGRect(origin: origin, size: CGSize(width: fine[i].width, height: fine[i].height))
        }
        let union = rects.reduce(CGRect.null) { $0.union($1) }
        let x0 = ceil(axis == .row ? union.minX : rects.map(\.minX).max()!)
        let y0 = ceil(axis == .column ? union.minY : rects.map(\.minY).max()!)
        let x1 = floor(axis == .row ? union.maxX : rects.map(\.maxX).min()!)
        let y1 = floor(axis == .column ? union.maxY : rects.map(\.maxY).min()!)
        let w = Int(x1-x0)/2*2, h = Int(y1-y0)/2*2
        guard w >= 32, h >= 32, w*h <= group.count*fine[group[0]].values.count else { return nil }
        var values = [Double](repeating: 0, count: w*h)
        var weights = [Float](repeating: 0, count: w*h)
        for (i, r) in zip(group, rects) {
            let left = max(0,Int(ceil(r.minX-x0))), right = min(w,Int(ceil(r.maxX-x0)))
            let top = max(0,Int(ceil(r.minY-y0))), bottom = min(h,Int(ceil(r.maxY-y0)))
            guard left < right, top < bottom else { return nil }
            for y in top..<bottom {
                if y % 64 == 0 { try cancellation.check() }
                let sy = Double(y)+y0-r.minY
                for x in left..<right {
                    let sx = Double(x)+x0-r.minX, p = y*w+x
                    let weight = Float(min(sx+1, r.width-sx, sy+1, r.height-sy, 32))
                    values[p] += Double(weight)*fine[i].sample(sx,sy); weights[p] += weight
                }
            }
        }
        for i in values.indices {
            guard weights[i] > 0 else { return nil }
            values[i] /= Double(weights[i])
        }
        var half = [Double](); half.reserveCapacity(w*h/4)
        for y in stride(from: 0, to: h, by: 2) {
            for x in stride(from: 0, to: w, by: 2) {
                let i = y*w+x
                half.append((values[i]+values[i+1]+values[i+w]+values[i+w+1])/4)
            }
        }
        return Slice(anchor: group[0], origin: CGPoint(x: x0,y: y0),
                     coarse: .init(width: w/2,height: h/2,values: half), fine: .init(width: w,height: h,values: values))
    }
}
