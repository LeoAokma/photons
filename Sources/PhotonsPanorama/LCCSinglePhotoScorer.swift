import Foundation

/// Single-frame optical-origin search in right/up millimetres. The camera shift
/// is the negative of an offset. All candidates share one mask of useful RAW
/// samples, and must cover the sensor with measurements from the selected field.
enum LCCSinglePhotoScorer {
    struct Result {
        let offsetMM: CGPoint
        let bestOffsetMM: CGPoint
        let usesLegacy: Bool
        let spreadMM: Double
        var uncertain = false
        var usesCutoffGeometry = false

        /// Mark inferred positions as provisional in the existing manifest.
        /// Render one translated calibration, even for a broad posterior.
        var weightedOffsets: [LCCWeightedOffset]? {
            guard uncertain || usesCutoffGeometry else { return nil }
            return [LCCWeightedOffset(offsetMM:offsetMM, weight:1,
                                      usesCutoffGeometry:usesCutoffGeometry ? true : nil)]
        }
    }

    private static let width = 48, height = 36
    private static let count = width * height
    private typealias Pixel = SIMD3<Float>
    private static let kernel: [Float] = {
        let values = (-4...4).map { Float(exp(-0.5 * pow(Double($0) / 0.9, 2))) }
        let sum = values.reduce(0, +)
        return values.map { $0 / sum }
    }()

    private struct Stencil {
        let a: Int, b: Int, c: Int
    }

    private struct Direction {
        let samples: [Stencil]
        let short: Bool
    }

    private static func directions(_ usable: [Bool]) -> [Direction] {
        var groups: [Direction] = []
        for h in [3, 7] {
            for (dx, dy) in [(h, 0), (0, h), (h, h), (-h, h)] {
                var samples: [Stencil] = []
                for y in stride(from: 2 + abs(dy), to: height - 2 - abs(dy), by: 3) {
                    for x in stride(from: 2 + abs(dx), to: width - 2 - abs(dx), by: 3) {
                        let i = y * width + x, delta = dy * width + dx
                        if usable[i-delta], usable[i], usable[i+delta] {
                            samples.append(.init(a: i-delta, b: i, c: i+delta))
                        }
                    }
                }
                if samples.count >= 8 { groups.append(.init(samples: samples, short: h == 3)) }
            }
        }
        return groups
    }

    /// Separable Gaussian, with constant edge extension. Invalid pixels have
    /// zero mass in the numerator and denominator of the masked convolution.
    private static func smooth(_ image: [Pixel]) -> [Pixel] {
        var mid = [Pixel](repeating: .zero, count: count), result = mid
        for y in 0..<height {
            for x in 0..<width {
                var sum = Pixel.zero
                for k in -4...4 { sum += image[y*width + max(0, min(width-1, x+k))] * kernel[k+4] }
                mid[y*width+x] = sum
            }
        }
        for y in 0..<height {
            for x in 0..<width {
                var sum = Pixel.zero
                for k in -4...4 { sum += mid[max(0, min(height-1, y+k))*width+x] * kernel[k+4] }
                result[y*width+x] = sum
            }
        }
        return result
    }

    private static func channels(_ rgb: SIMD3<Double>) -> Pixel {
        let green = log2(rgb.y)
        return Pixel(Float(green), Float(log2(rgb.x) - green), Float(log2(rgb.z) - green))
    }

    private static func percentile(_ sorted: [Double], _ fraction: Double) -> Double {
        let location = fraction * Double(sorted.count-1), i = Int(location)
        return sorted[i] + (location - Double(i)) * (sorted[min(sorted.count-1, i+1)] - sorted[i])
    }

    private static func uniformAfterCorrection(raster: PanoramaRaster, points: [CGPoint],
                                               field: LCCOrientedField, offset: CGPoint, checkCorners: Bool) -> Bool {
        var red: [Double] = [], green: [Double] = [], blue: [Double] = [], original: [Double] = []
        for y in 2..<height-2 {
            for x in 2..<width-2 {
                let i = y*width+x, j = i*4
                let rgb = SIMD3(Double(raster.rgba[j]), Double(raster.rgba[j+1]), Double(raster.rgba[j+2]))
                guard rgb.min() > 0.001, rgb.max() < 0.97, rgb.x.isFinite, rgb.y.isFinite, rgb.z.isFinite else { continue }
                let p = CGPoint(x: points[i].x-offset.x, y: points[i].y-offset.y)
                guard let gain = field.gain(at: p) else { return false }
                let v = rgb * gain
                original.append(log2(rgb.y))
                red.append(log2(v.x)); green.append(log2(v.y)); blue.append(log2(v.z))
            }
        }
        guard red.count >= 100 else { return false }
        func span(_ samples: [Double]) -> Double {
            let s = samples.sorted()
            return percentile(s, 0.85) - percentile(s, 0.15)
        }
        let greenSpan = span(green)
        guard (span(red) + greenSpan + span(blue)) / 3 <= 0.50 else { return false }
        guard checkCorners, greenSpan > 0.6 * span(original) else { return true }
        // The trimmed interior alone can accept a smooth scene with one
        // badly overexposed corner. Only veto the proposed position here.
        let reference = percentile(green.sorted(),0.5)
        for left in [0,width-5] { for top in [0,height-4] {
            var corner = [Double]()
            for row in top..<top+4 { for col in left..<left+5 {
                let i = row*width+col, value = Double(raster.rgba[i*4+1])
                let p = CGPoint(x:points[i].x-offset.x,y:points[i].y-offset.y)
                if value > 0.001, value < 0.97, let g = field.gain(at:p) {
                    corner.append(log2(value*g.y))
                }
            }}
            if corner.count >= 10, percentile(corner.sorted(),0.5) > reference+0.25 { return false }
        }}
        return true
    }

    private static func axis(_ range: ClosedRange<Double>, step: Double) -> [Double] {
        guard range.lowerBound < range.upperBound else { return [range.lowerBound] }
        var values = [range.lowerBound]
        var next = (floor(range.lowerBound / step) + 1) * step
        while next < range.upperBound {
            if next > range.lowerBound { values.append(next) }
            next += step
        }
        values.append(range.upperBound)
        return values
    }

    private static func residual(_ corrected: [Pixel], groups: [Direction]) -> (Double, Double) {
        var curvature = 0.0, chromatic = 0.0, shortCount = 0
        for group in groups {
            let scale = group.short ? 0.22 : 0.7
            let inverse = Pixel(Float(1 / (0.1 * scale)), Float(1 / (0.045 * scale)), Float(1 / (0.045 * scale)))
            var cc = 0.0, slope = 0.0
            for sample in group.samples {
                let a = corrected[sample.a], b = corrected[sample.b], c = corrected[sample.c]
                let d = (a+c-b*2)*inverse, dd = d*d
                cc += Double(log1p(dd.x) + log1p(dd.y) + log1p(dd.z))
                if group.short {
                    let e = (c-a) / 0.028
                    slope += Double(log1p(e.y*e.y) + log1p(e.z*e.z))
                }
            }
            curvature += cc / Double(3*group.samples.count)
            if group.short { shortCount += 1; chromatic += slope / Double(2*group.samples.count) }
        }
        return (curvature / Double(groups.count), chromatic / Double(shortCount))
    }

    static func solve(raster: PanoramaRaster, sensor: SensorSize, field: LCCOrientedField,
                      xRange: ClosedRange<Double>, yRange: ClosedRange<Double>, legacyOffset: CGPoint?,
                      hasReading: Bool = false, cancellation: PanoramaCancellation) throws -> Result? {
        try cancellation.check()
        guard raster.width == width, raster.height == height, raster.rgba.count == count*4,
              sensor.width.isFinite, sensor.height.isFinite, sensor.width > 0, sensor.height > 0,
              xRange.lowerBound.isFinite, xRange.upperBound.isFinite, yRange.lowerBound.isFinite,
              yRange.upperBound.isFinite else { return nil }
        // Each millimetre in the single sensor frame is a measured millimetre.
        let field = field.scaled(by:1)
        let footprint = LCCProfileFootprint(center: .zero, size: CGSize(width: sensor.width, height: sensor.height), region: field.region, allowsFit: false)
        var points: [CGPoint] = [], logRGB: [Pixel] = [], valid: [Bool] = []
        for y in 0..<height {
            for x in 0..<width {
                points.append(CGPoint(x: ((Double(x)+0.5)/Double(width)-0.5)*sensor.width,
                                      y: (0.5-(Double(y)+0.5)/Double(height))*sensor.height))
                let j = (y*width+x)*4
                let v = SIMD3(Double(raster.rgba[j]), Double(raster.rgba[j+1]), Double(raster.rgba[j+2]))
                let good = v.min() > 0.00005 && v.max() < 0.995 && v.x.isFinite && v.y.isFinite && v.z.isFinite
                valid.append(good); logRGB.append(good ? channels(v) : .zero)
            }
        }
        let boundary = hasReading ? LCCOcclusionGeometry.Boundary() : LCCOcclusionGeometry.boundary(
            green: (0..<count).map { Double(raster.rgba[$0*4+1]) }, width:width, height:height, sensor:sensor)
        for i in boundary.excluded {
            valid[i] = false
            logRGB[i] = .zero
        }
        guard valid.filter({ $0 }).count >= 100 else { return nil }
        let arcOrigin = try LCCOcclusionGeometry.solve(boundary, field:field, footprint:footprint,
                                                   xRange:xRange, yRange:yRange, cancellation:cancellation)
        // The illuminated part of a flat can locate the axis more precisely
        // than a short arc. Require agreement within two proxy samples, and
        // retain the arc provenance. A smooth sky alone cannot veto an arc.
        let tolerance = 2 * max(sensor.width/Double(width), sensor.height/Double(height))
        if let p = legacyOffset, xRange.contains(p.x), yRange.contains(p.y),
           arcOrigin.map({ hypot($0.x-p.x, $0.y-p.y) <= tolerance }) ?? true {
            if uniformAfterCorrection(raster:raster, points:points, field:field, offset:p,
                                      checkCorners:!hasReading && arcOrigin == nil) {
                return Result(offsetMM:p, bestOffsetMM:p, usesLegacy:true, spreadMM:0,
                              usesCutoffGeometry:arcOrigin != nil)
            }
        }
        if let p = arcOrigin {
            return Result(offsetMM:p, bestOffsetMM:p, usesLegacy:false, spreadMM:0, usesCutoffGeometry:true)
        }
        guard let limits = LCCProfileFootprint.possibleOrigins(for: [footprint], x: xRange, y: yRange) else { return nil }
        let mass = smooth(valid.map { Pixel(repeating: $0 ? 1 : 0) }).map(\.x)
        let groups = directions(valid.indices.map { valid[$0] && mass[$0] > 0.70 })
        guard groups.count >= 4, groups.contains(where: { $0.short }), groups.contains(where: { !$0.short }) else { return nil }
        // Keep the search bounded for custom bodies and extremely large image circles.
        let grid = max(4.0, (limits.x.upperBound-limits.x.lowerBound)/24, (limits.y.upperBound-limits.y.lowerBound)/24)
        let xs = axis(limits.x, step: grid), ys = axis(limits.y, step: grid)
        var candidates: [CGPoint] = [], curvature: [Double] = [], chroma: [Double] = []
        for y in ys {
            for x in xs {
                try cancellation.check()
                let offset = CGPoint(x: x, y: y)
                guard LCCProfileFootprint.coveringScale(for:[footprint], offset:offset) == 1 else { continue }
                var corrected = logRGB, covered = true
                for i in points.indices where valid[i] {
                    let p = CGPoint(x: points[i].x-x, y: points[i].y-y)
                    guard let g = field.gain(at: p) else { covered = false; break }
                    corrected[i] += channels(g)
                }
                guard covered else { continue }
                corrected = smooth(corrected)
                for i in corrected.indices where mass[i] > 0 { corrected[i] /= mass[i] }
                let (curve, color) = residual(corrected, groups: groups)
                guard curve.isFinite, color.isFinite else { continue }
                curvature.append(curve); chroma.append(color)
                candidates.append(offset)
            }
        }
        guard !candidates.isEmpty else { return nil }
        let scores = sceneScores(candidates, curvature:curvature, chroma:chroma, hasReading:hasReading)
        guard !hasReading, let center = candidates.firstIndex(of:.zero),
              let best = scores.indices.min(by:{scores[$0]<scores[$1]}) else {
            return select(candidates, scores:scores, footprint:footprint)
        }
        let benefit = improvement(curvature, chroma, from:center, to:best)
        guard benefit < 0.06 else { return select(candidates, scores:scores, footprint:footprint) }

        // Compare *positions* using the native plate's peak corner-to-center
        // rise. Never attenuate the field or its individual channels.
        func lift(_ p: CGPoint) -> Double {
            guard let mid = field.gain(at:CGPoint(x:-p.x,y:-p.y)) else { return 0 }
            var peak = mid.y
            for i in [0,width-1,count-width,count-1] {
                let q = CGPoint(x:points[i].x-p.x,y:points[i].y-p.y)
                if let gain = field.gain(at:q) { peak = max(peak,gain.y) }
            }
            return log2(peak/mid.y)
        }
        let reference = lift(.zero)
        let weak = reference < 0.5
        // Weakly vignetted plates give much less information about position.
        // Fade the location prior out at 6% residual improvement (3% otherwise).
        let uncertainty = max(0, 1 - max(0,benefit) / (weak ? 0.06 : 0.03))
        guard uncertainty > 0 else { return select(candidates, scores:scores, footprint:footprint) }
        let guarded = candidates.indices.map { i -> Double in
            let p = candidates[i]
            let extra = max(0,lift(p) - 1.5 * reference)
            let distanceSquared = (p.x*p.x + p.y*p.y) / (4*4) // In 4 mm search steps.
            return scores[i] + uncertainty*uncertainty * (0.15*extra*extra + (weak ? 0.5*distanceSquared : 0))
        }
        var result = select(candidates,scores:guarded,footprint:footprint)
        if weak || result?.bestOffsetMM != candidates[best] { result?.uncertain = true }
        return result
    }

    private static func improvement(_ curvature: [Double], _ chroma: [Double], from center: Int, to best: Int) -> Double {
        func relative(_ values: [Double]) -> Double {
            (values[center] - values[best]) / max(values[center], 0.001)
        }
        return 0.85 * relative(curvature) + 0.15 * relative(chroma)
    }

    /// Compare evidence before normalizing it. In a textured scene the candidates
    /// can differ by less than one percent of the scene residual, yet normalization
    /// alone would give that small difference the same weight as a clear minimum.
    static func sceneScores(_ candidates: [CGPoint], curvature: [Double], chroma: [Double],
                            hasReading: Bool) -> [Double] {
        func normalized(_ values: [Double]) -> (cost: [Double], contrast: Double) {
            let s = values.sorted()
            let difference = percentile(s, 0.8) - s[0]
            let spread = max(0.0001, difference)
            return (values.map { ($0 - s[0]) / spread }, difference / max(0.001, s[0]))
        }
        let curve = normalized(curvature), color = normalized(chroma)
        guard !hasReading, let center = candidates.firstIndex(of:.zero) else {
            return zip(curve.cost, color.cost).map { 0.85*$0 + 0.15*$1 }
        }

        // If curvature barely distinguishes positions, let independent chromatic
        // gradients contribute more, provided they have measurable contrast.
        let weakCurve = max(0, 1 - curve.contrast / 0.05)
        let colorWeight = 0.15 + 0.40 * weakCurve * min(1, color.contrast / 0.02)
        let scores = zip(curve.cost, color.cost).map { (1-colorWeight)*$0 + colorWeight*$1 }
        guard let best = scores.indices.min(by:{ scores[$0] < scores[$1] }) else { return scores }

        // Keep the original residual weights as an independent check against the
        // measured central field. A 1% improvement removes the prior entirely.
        let benefit = improvement(curvature, chroma, from:center, to:best)
        let penalty = 0.15 * max(0, 1 - max(0, benefit) / 0.01)
        guard penalty > 0 else { return scores }
        // At 20 mm the maximum penalty equals five softmax temperature units.
        // Never invent an unmeasured position or change mechanical travel bounds.
        return candidates.indices.map { i in
            let p = candidates[i]
            return scores[i] + penalty * (p.x*p.x + p.y*p.y) / (20*20)
        }
    }

    /// Average coordinates, never response curves. In a non-convex atlas
    /// the mean may land in a hole. Keep the verified peak in that case.
    static func select(_ candidates: [CGPoint], scores: [Double], footprint: LCCProfileFootprint? = nil) -> Result? {
        guard candidates.count == scores.count,
              let best = scores.indices.min(by: { scores[$0] < scores[$1] }) else { return nil }
        let peak = candidates[best]
        let raw = scores.map { exp(-($0-scores[best])/0.03) }, total = raw.reduce(0,+)
        var mean = CGPoint.zero, nearMass = 0.0
        for (p,w) in zip(candidates,raw) {
            mean.x += p.x * (w/total)
            mean.y += p.y * (w/total)
            if hypot(p.x-peak.x,p.y-peak.y) <= 4.01 { nearMass += w/total }
        }
        var variance = 0.0
        for (p,w) in zip(candidates,raw) {
            variance += (w/total) * ((p.x-mean.x)*(p.x-mean.x) + (p.y-mean.y)*(p.y-mean.y))
        }
        let uncertain = nearMass < 0.9
        let covered = footprint.map { LCCProfileFootprint.coveringScale(for:[$0],offset:mean) != nil } ?? true
        return Result(offsetMM:uncertain && covered ? mean : peak, bestOffsetMM:peak, usesLegacy:false,
                      spreadMM:sqrt(variance), uncertain:uncertain)
    }
}
