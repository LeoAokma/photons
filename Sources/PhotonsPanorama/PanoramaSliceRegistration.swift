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
        var axis: PanoramaAxisBindings.Axis? = nil
        var members: [Int] = []
    }
    struct Result {
        let origins: [CGPoint]
        let scores: [Double]
        var narrowSeams: [PanoramaNarrowSeam] = []
        var pieces: [[Int]] = []
        var complete = true
    }

    static func solve(fine: [GrayRaster], coarse: [GrayRaster], positions: [Int: PanoramaShiftPosition],
                      pixelsPerMM: CGSize?, bindings: PanoramaAxisBindings, allowLowConfidence: Bool = false, keepPieces: Bool = false, cancellation: PanoramaCancellation,
                      progress: PanoramaEngine.Progress) throws -> Result {
        let frames = Array(fine.indices)
        guard (bindings.rows + bindings.columns).joined().allSatisfy(frames.indices.contains) else {
            throw PanoramaFailure(L10n.tr("panorama.bind.invalid"))
        }
        let rowLinks = bindings.rows.reduce(0) { $0 + $1.count - 1 }
        let columnLinks = bindings.columns.reduce(0) { $0 + $1.count - 1 }
        let firstAxis: PanoramaAxisBindings.Axis = rowLinks >= columnLinks ? .row : .column
        let otherAxis: PanoramaAxisBindings.Axis = firstAxis == .row ? .column : .row
        var runs: [(axis: PanoramaAxisBindings.Axis, frames: [Int])] = []
        var grouped = Set<Int>()
        for axis in [firstAxis, otherAxis] {
            for group in bindings.groups(on: axis) {
                let unused = group.filter { !grouped.contains($0) }
                if unused.count >= 2 {
                    runs.append((axis, unused))
                    grouped.formUnion(unused)
                }
            }
        }
        var readings = positions
        let row = bindings.labels(on: .row, count: frames.count)
        let column = bindings.labels(on: .column, count: frames.count)
        func expected(_ a: Int, _ b: Int) -> PanoramaShiftPosition {
            let delta = pixelsPerMM.flatMap { scale in readings[a].flatMap { pa in readings[b]?.difference(from: pa, pixelsPerMM: scale) } }
            return .init(x: column[a] == column[b] ? 0 : delta?.x, y: row[a] == row[b] ? 0 : delta?.y)
        }
        let radius = max(4, max(pixelsPerMM?.width ?? 0, pixelsPerMM?.height ?? 0) * 1.5)
        func single(_ i: Int) -> Slice { Slice(anchor: i, origin: .zero, coarse: coarse[i], fine: fine[i]) }
        var internalEdges: [Edge] = []
        var slopes: [Double] = []
        for (axis, group) in runs {
            progress(L10n.tr("panorama.bind.matchGroup", numbers(group)))
            for (k, a) in group.enumerated() { for b in group.dropFirst(k+1) {
                try cancellation.check()
                var edge = try match(single(a), single(b), expected: expected(a,b), radius: radius, cancellation: cancellation)
                if edge == nil, frames.count == 2, axis == .row, column[a] != column[b],
                   let m = try TranslationRegistration.horizontalMarginMatch(fine[a], fine[b], cancellation: cancellation) {
                    edge = Edge(a: a, b: b, offset: m.offset, score: m.score)
                }
                if let e = edge {
                    let along = axis == .row ? e.offset.x : e.offset.y
                    let across = axis == .row ? e.offset.y : e.offset.x
                    // A small sensor-to-stage roll appears as transverse pixel motion within a run.
                    if abs(across) <= 3 + abs(along) * 0.05 {
                        internalEdges.append(e)
                        if abs(along) > 32 { slopes.append((axis == .row ? across : -across) / along) }
                    }
                }
            }}
        }
        var angle = atan(median(slopes))
        // Keep an already consistent fit. With an even sample, picking only the upper median
        // can put a measured run just outside tolerance despite a valid shared roll.
        if !slopes.isEmpty, slopes.count.isMultiple(of: 2) {
            let sorted = slopes.sorted(), mid = sorted.count/2
            let middle = atan((sorted[mid-1]+sorted[mid])/2)
            func transverseResidual(_ roll: Double) -> Double {
                internalEdges.map { e in
                    let columnRun = column[e.a] == column[e.b]
                    return abs(columnRun ? cos(roll)*e.offset.x + sin(roll)*e.offset.y
                                         : -sin(roll)*e.offset.x + cos(roll)*e.offset.y)
                }.max() ?? 0
            }
            if transverseResidual(angle) > 3, transverseResidual(middle) < transverseResidual(angle) { angle = middle }
        }
        if runs.count == 1, runs[0].frames.count == frames.count,
           let origins = fit(frames, edges: internalEdges, columns: column, rows: row, angle: angle),
           !internalEdges.isEmpty {
            return result(frames, origins: origins, edges: internalEdges)
        }
        var edges: [Edge] = [], slices: [Slice] = []
        for (axis, group) in runs {
            let measured = internalEdges.filter { group.contains($0.a) && group.contains($0.b) }
            if let local = fit(group, edges: measured, columns: column, rows: row, angle: angle),
               let slice = try composite(group, origins: local, fine: fine, axis: axis, cancellation: cancellation) {
                slices.append(slice)
                edges += measured
                if let pixelsPerMM {
                    // Convert readings on any member to the strip anchor, independently on each
                    // axis. A reading directly on the anchor already has the desired reference.
                    var xs: [Double] = [], ys: [Double] = []
                    for (i,p) in zip(group,local) {
                        if let x = positions[i]?.x {
                            xs.append(x - (cos(angle)*p.x + sin(angle)*p.y)/pixelsPerMM.width)
                        }
                        if let y = positions[i]?.y {
                            ys.append(y + (-sin(angle)*p.x + cos(angle)*p.y)/pixelsPerMM.height)
                        }
                    }
                    let anchor = positions[slice.anchor]
                    readings[slice.anchor] = .init(x: anchor?.x ?? (xs.isEmpty ? nil : median(xs)),
                                                    y: anchor?.y ?? (ys.isEmpty ? nil : median(ys)))
                }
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
        // A long strip can spend its descriptor budget on a single foreground object. If the
        // whole-strip graph is incomplete, seek independent matches in separated strip regions.
        if slices.count > 1 && (edges.isEmpty || fit(frames, edges: edges, columns: column, rows: row, angle: angle) == nil) {
            let regions = slices.map(sections)
            for i in slices.indices { for j in slices.indices where j > i {
                let a = slices[i].anchor, b = slices[j].anchor
                guard !edges.contains(where: { $0.a == a && $0.b == b }) else { continue }
                try cancellation.check()
                progress(L10n.tr("panorama.bind.regionMatch", String(i+1), String(j+1)))
                if let edge = try regionalMatch(regions[i], regions[j], expected: expected(a,b),
                                                radius: radius, cancellation: cancellation) {
                    edges.append(edge)
                }
            }}
        }
        let reliableEdges = edges
        var narrowSeams: [PanoramaNarrowSeam] = []
        if allowLowConfidence && slices.count > 1 && fit(frames, edges: edges, columns: column, rows: row, angle: angle) == nil {
            for (i, a) in slices.enumerated() { for j in slices.indices where j > i {
                let b = slices[j]
                guard let axis = a.axis, b.axis == axis,
                      !edges.contains(where: { $0.a == a.anchor && $0.b == b.anchor }) else { continue }
                try cancellation.check()
                progress(L10n.tr("panorama.bind.marginMatch", String(i+1), String(j+1)))
                let dx = b.origin.x - a.origin.x, dy = b.origin.y - a.origin.y
                let hint = expected(a.anchor,b.anchor)
                let rasterHint = PanoramaShiftPosition(x: hint.x.map { $0 + dx }, y: hint.y.map { $0 + dy })
                if let m = try PanoramaStripOverlap.match(a.fine, b.fine, axis: axis, expected: rasterHint,
                                                          radius: radius, cancellation: cancellation) {
                    let lengthA = Double(axis == .row ? a.fine.height : a.fine.width)
                    let lengthB = Double(axis == .row ? b.fine.height : b.fine.width)
                    let shift = axis == .row ? m.offset.y : m.offset.x
                    let overlap = max(0, min(lengthA, shift+lengthB) - max(0, shift)) / min(lengthA,lengthB)
                    narrowSeams.append(.init(first: a.members,
                                             second: b.members, overlapFraction: overlap))
                    edges.append(Edge(a: a.anchor, b: b.anchor,
                                      offset: CGPoint(x: m.offset.x-dx, y: m.offset.y-dy), score: m.score))
                }
            }}
        }
        let origins = edges.isEmpty ? nil : fit(frames, edges: edges, columns: column, rows: row, angle: angle)
        if !keepPieces {
            guard let origins else { throw PanoramaFailure(L10n.tr("panorama.bind.insufficient")) }
            var solution = result(frames, origins: origins, edges: edges)
            solution.narrowSeams = narrowSeams
            return solution
        }

        // Freeze only components whose ordinary image measurements fit together. If a loop
        // conflicts, each individually solved strip stays intact and can be moved separately.
        var labels = frames
        for e in reliableEdges where labels[e.a] != labels[e.b] {
            let before = labels[e.b], after = labels[e.a]
            for i in frames where labels[i] == before { labels[i] = after }
        }
        var pieces: [[Int]] = []
        var draft = Array(repeating: CGPoint.zero, count: frames.count)
        var cursor: CGFloat = 0
        func place(_ group: [Int], _ relative: [CGPoint]) {
            pieces.append(group)
            let bounds = zip(group, relative).reduce(CGRect.null) { box, pair in
                box.union(CGRect(origin: pair.1, size: CGSize(width: fine[pair.0].width, height: fine[pair.0].height)))
            }
            for (i,p) in zip(group, relative) {
                draft[i] = CGPoint(x: p.x-bounds.minX, y: cursor+p.y-bounds.minY)
            }
            cursor += bounds.height*0.85
        }
        for component in Dictionary(grouping: frames, by: { labels[$0] }).values.sorted(by: { $0[0] < $1[0] }) {
            func local(_ group: [Int]) -> [CGPoint]? {
                fit(group, edges: reliableEdges.filter { group.contains($0.a) && group.contains($0.b) },
                    columns: column, rows: row, angle: angle)
            }
            if let relative = local(component) { place(component,relative); continue }
            for slice in slices where component.contains(slice.anchor) {
                let members = slice.members.isEmpty ? [slice.anchor] : slice.members
                if let relative = local(members) { place(members,relative) }
                else { for i in members { place([i],[.zero]) } }
            }
        }
        // Unverified measurements may seed the two movable photos, never an accepted edge.
        // Keep the default stagger when neither the readings nor a binding suggests an axis.
        if origins == nil, frames.count == 2, pieces.count == 2 {
            let delta = expected(0, 1)
            let dx = delta.x ?? 0, dy = delta.y ?? 0
            if (dx != 0 || dy != 0), abs(dx) < Double(fine[0].width), abs(dy) < Double(fine[0].height) {
                draft[1] = CGPoint(x: dx, y: dy)
            } else if row[0] == row[1], column[0] != column[1] {
                draft[1] = CGPoint(x: Double(fine[0].width) * 0.85, y: 0)
            }
        }
        var solution = result(frames, origins: origins ?? draft, edges: origins == nil ? reliableEdges : edges)
        solution.narrowSeams = origins == nil ? [] : narrowSeams
        solution.pieces = pieces
        solution.complete = origins != nil
        return solution
    }

    private static func result(_ frames: [Int], origins: [CGPoint], edges: [Edge]) -> Result {
        let scores = frames.map { i in edges.filter { $0.a == i || $0.b == i }.map(\.score).max() ?? 0 }
        return Result(origins: origins, scores: scores)
    }

    private static func numbers(_ group: [Int]) -> String { group.map { String($0 + 1) }.joined(separator: ", ") }

    private static func match(_ a: Slice, _ b: Slice, expected: PanoramaShiftPosition, radius: Double,
                              verifyRegion: Bool = false, cancellation: PanoramaCancellation) throws -> Edge? {
        let dx = b.origin.x - a.origin.x, dy = b.origin.y - a.origin.y
        let sx = Double(a.coarse.width) / Double(a.fine.width), sy = Double(a.coarse.height) / Double(a.fine.height)
        let hint = PanoramaShiftPosition(x: expected.x.map { ($0 + dx) * sx }, y: expected.y.map { ($0 + dy) * sy })
        guard let m = try TranslationRegistration.align(a.coarse, b.coarse, expected: hint, radius: radius * max(sx,sy),
                                                        cancellation: cancellation) else { return nil }
        if verifyRegion {
            let bounds = m.anchors.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
            guard m.inliers >= 12, bounds.width >= 32, bounds.height >= 24,
                  TranslationRegistration.correlation(a.coarse, b.coarse, offset: m.offset) > 0.7 else { return nil }
        }
        let start = CGPoint(x: m.offset.x / sx, y: m.offset.y / sy)
        let anchors = m.anchors.map { CGPoint(x: $0.x / sx, y: $0.y / sy) }
        let refined = TranslationRegistration.refine(a.fine, b.fine, offset: start, radius: 2, anchors: anchors)
        guard refined.score > (verifyRegion ? 0.8 : 0.7) else { return nil }
        return Edge(a: a.anchor, b: b.anchor, offset: CGPoint(x: refined.offset.x-dx, y: refined.offset.y-dy), score: refined.score)
    }

    private static func sections(_ slice: Slice) -> [Slice] {
        let horizontal = slice.coarse.width >= slice.coarse.height
        let length = horizontal ? slice.coarse.width : slice.coarse.height
        let count = min(3, length / 64)
        guard count >= 2 else { return [slice] }
        func crop(_ raster: GrayRaster, from lo: Int, to hi: Int) -> GrayRaster {
            if !horizontal {
                return GrayRaster(width: raster.width, height: hi-lo,
                                  values: Array(raster.values[(lo*raster.width)..<(hi*raster.width)]))
            }
            let rows = (0..<raster.height).flatMap { y in raster.values[(y*raster.width+lo)..<(y*raster.width+hi)] }
            return GrayRaster(width: hi-lo, height: raster.height, values: rows)
        }
        let fineLength = horizontal ? slice.fine.width : slice.fine.height
        return (0..<count).map { k in
            let lo = k*length/count, hi = (k+1)*length/count
            let start = lo*fineLength/length, end = hi*fineLength/length
            let offset = CGFloat(start)
            let origin = CGPoint(x: slice.origin.x + (horizontal ? offset : 0),
                                 y: slice.origin.y + (horizontal ? 0 : offset))
            return Slice(anchor: slice.anchor, origin: origin, coarse: crop(slice.coarse, from: lo, to: hi),
                         fine: crop(slice.fine, from: start, to: end))
        }
    }

    private static func regionalMatch(_ a: [Slice], _ b: [Slice], expected: PanoramaShiftPosition,
                                      radius: Double, cancellation: PanoramaCancellation) throws -> Edge? {
        guard a.count >= 2, b.count >= 2 else { return nil }
        var found: [Edge] = []
        for left in a { for right in b {
            try cancellation.check()
            if let edge = try match(left,right,expected: expected,radius: radius,verifyRegion: true,cancellation: cancellation) {
                found.append(edge)
            }
        }}
        guard let best = found.max(by: { $0.score < $1.score }),
              found.allSatisfy({ hypot($0.offset.x-best.offset.x, $0.offset.y-best.offset.y) <= 4 }) else { return nil }
        return best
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
                     coarse: .init(width: w/2,height: h/2,values: half), fine: .init(width: w,height: h,values: values), axis: axis, members: group)
    }
}
