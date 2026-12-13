import Foundation

/// Single-frame optical-origin search in right/up millimetres. The camera shift
/// is the negative of an offset. All candidates share one mask of useful RAW
/// samples, and must cover the sensor with measurements from the selected field.
enum LCCSinglePhotoScorer {
    struct Candidate {
        let offsetMM: CGPoint
        let profileScale: Double
        var weight: Double
    }

    struct Result {
        /// A representative point for the diagram. A mixture must render its component fields.
        let offsetMM: CGPoint
        let bestOffsetMM: CGPoint
        let candidates: [Candidate]
        let strength: Double
        let usesLegacy: Bool
        /// Posterior RMS separation about the representative point, in mm.
        let spreadMM: Double
        var protectsCutoff = false

        /// Single guarded hypotheses also need a map and must not be saved
        /// as confirmed physical readings.
        var weightedOffsets: [LCCWeightedOffset]? {
            guard candidates.count > 1 || protectsCutoff || strength < 1 else { return nil }
            return candidates.map {
                LCCWeightedOffset(offsetMM:$0.offsetMM, weight:$0.weight * strength,
                                  profileScale:$0.profileScale, protectsCutoff:protectsCutoff ? true : nil)
            }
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
                                               field: LCCOrientedField, offset: CGPoint) -> Bool {
        var red: [Double] = [], green: [Double] = [], blue: [Double] = []
        for y in 2..<height-2 {
            for x in 2..<width-2 {
                let i = y*width+x, j = i*4
                let rgb = SIMD3(Double(raster.rgba[j]), Double(raster.rgba[j+1]), Double(raster.rgba[j+2]))
                guard rgb.min() > 0.001, rgb.max() < 0.97, rgb.x.isFinite, rgb.y.isFinite, rgb.z.isFinite else { continue }
                let p = CGPoint(x: points[i].x-offset.x, y: points[i].y-offset.y)
                guard let gain = field.gain(at: p) else { return false }
                let v = rgb * gain
                red.append(log2(v.x)); green.append(log2(v.y)); blue.append(log2(v.z))
            }
        }
        guard red.count >= 100 else { return false }
        func span(_ samples: [Double]) -> Double {
            let s = samples.sorted()
            return percentile(s, 0.85) - percentile(s, 0.15)
        }
        return (span(red) + span(green) + span(blue)) / 3 <= 0.50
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
        let footprint = LCCProfileFootprint(center: .zero, size: CGSize(width: sensor.width, height: sensor.height), region: field.region, allowsFit: field.field.allowsCoverageFit)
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
        // still protect the cutoff. A smooth sky alone cannot veto an arc.
        let tolerance = 2 * max(sensor.width/Double(width), sensor.height/Double(height))
        if let p = legacyOffset, xRange.contains(p.x), yRange.contains(p.y),
           arcOrigin.map({ hypot($0.x-p.x, $0.y-p.y) <= tolerance }) ?? true {
            let scale = field.profileScale * LCCProfileFootprint.scale(for: [footprint], offset: p)
            if uniformAfterCorrection(raster: raster, points: points, field: field.scaled(by: scale), offset: p) {
                return Result(offsetMM: p, bestOffsetMM: p, candidates: [.init(offsetMM: p, profileScale: scale, weight: 1)],
                              strength: 1, usesLegacy: true, spreadMM: 0, protectsCutoff:arcOrigin != nil)
            }
        }
        if let p = arcOrigin {
            return Result(offsetMM:p, bestOffsetMM:p,
                          candidates:[.init(offsetMM:p, profileScale:field.profileScale, weight:1)],
                          strength:1, usesLegacy:false, spreadMM:0, protectsCutoff:true)
        }
        guard let limits = LCCProfileFootprint.possibleOrigins(for: [footprint], x: xRange, y: yRange) else { return nil }
        let mass = smooth(valid.map { Pixel(repeating: $0 ? 1 : 0) }).map(\.x)
        let groups = directions(valid.indices.map { valid[$0] && mass[$0] > 0.70 })
        guard groups.count >= 4, groups.contains(where: { $0.short }), groups.contains(where: { !$0.short }) else { return nil }
        // Keep the search bounded for custom bodies and extremely large image circles.
        let grid = max(4.0, (limits.x.upperBound-limits.x.lowerBound)/24, (limits.y.upperBound-limits.y.lowerBound)/24)
        let xs = axis(limits.x, step: grid), ys = axis(limits.y, step: grid)
        var candidates: [Candidate] = [], curvature: [Double] = [], chroma: [Double] = []
        for y in ys {
            for x in xs {
                try cancellation.check()
                let offset = CGPoint(x: x, y: y)
                guard let fit = LCCProfileFootprint.coveringScale(for: [footprint], offset: offset) else { continue }
                let scale = field.profileScale * fit, measured = field.scaled(by: scale)
                var corrected = logRGB, covered = true
                for i in points.indices where valid[i] {
                    let p = CGPoint(x: points[i].x-x, y: points[i].y-y)
                    guard let g = measured.gain(at: p) else { covered = false; break }
                    corrected[i] += channels(g)
                }
                guard covered else { continue }
                corrected = smooth(corrected)
                for i in corrected.indices where mass[i] > 0 { corrected[i] /= mass[i] }
                let (curve, color) = residual(corrected, groups: groups)
                guard curve.isFinite, color.isFinite else { continue }
                curvature.append(curve); chroma.append(color)
                candidates.append(.init(offsetMM: offset, profileScale: scale, weight: 1))
            }
        }
        guard !candidates.isEmpty else { return nil }
        let scores = sceneScores(candidates, curvature:curvature, chroma:chroma, hasReading:hasReading)
        return select(candidates, scores:scores)
    }

    /// Compare evidence before normalizing it. In a textured scene the candidates
    /// can differ by less than one percent of the scene residual, yet normalization
    /// alone would give that small difference the same weight as a clear minimum.
    static func sceneScores(_ candidates: [Candidate], curvature: [Double], chroma: [Double],
                            hasReading: Bool) -> [Double] {
        func normalized(_ values: [Double]) -> (cost: [Double], contrast: Double) {
            let s = values.sorted()
            let difference = percentile(s, 0.8) - s[0]
            let spread = max(0.0001, difference)
            return (values.map { ($0 - s[0]) / spread }, difference / max(0.001, s[0]))
        }
        let curve = normalized(curvature), color = normalized(chroma)
        guard !hasReading, let center = candidates.firstIndex(where: { $0.offsetMM == .zero }) else {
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
        func improvement(_ values: [Double]) -> Double {
            (values[center] - values[best]) / max(values[center], 0.001)
        }
        let benefit = 0.85 * improvement(curvature) + 0.15 * improvement(chroma)
        let penalty = 0.15 * max(0, 1 - max(0, benefit) / 0.01)
        guard penalty > 0 else { return scores }
        // At 20 mm the maximum penalty equals five softmax temperature units.
        // Never invent an unmeasured position or change mechanical travel bounds.
        return candidates.indices.map { i in
            let p = candidates[i].offsetMM
            return scores[i] + penalty * (p.x*p.x + p.y*p.y) / (20*20)
        }
    }

    /// Weight the verified candidates by their relative evidence. A single best
    /// region retains full gain. A spatially ambiguous solution keeps up to eight
    /// measured locations and applies 85% of their weighted log gain.
    static func select(_ candidates: [Candidate], scores: [Double]) -> Result? {
        guard candidates.count == scores.count, let best = scores.indices.min(by: { scores[$0] < scores[$1] }) else { return nil }
        let peak = candidates[best].offsetMM
        let raw = scores.map { exp(-($0-scores[best])/0.03) }, total = raw.reduce(0,+)
        let weights = raw.map { $0/total }
        func distance(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(a.x-b.x, a.y-b.y) }
        let nearMass = candidates.indices.reduce(0.0) { $0 + (distance(candidates[$1].offsetMM, peak) <= 4.01 ? weights[$1] : 0) }
        func mean(_ points: [Candidate]) -> CGPoint {
            CGPoint(x: points.reduce(0) { $0+$1.weight*$1.offsetMM.x }, y: points.reduce(0) { $0+$1.weight*$1.offsetMM.y })
        }
        let all = candidates.indices.map { Candidate(offsetMM: candidates[$0].offsetMM, profileScale: candidates[$0].profileScale, weight: weights[$0]) }
        let center = mean(all)
        let spread = sqrt(all.reduce(0) { $0 + $1.weight * pow(distance(center, $1.offsetMM),2) })
        if nearMass >= 0.9 {
            return Result(offsetMM: peak, bestOffsetMM: peak,
                          candidates: [.init(offsetMM: peak, profileScale: candidates[best].profileScale, weight: 1)],
                          strength: 1, usesLegacy: false, spreadMM: spread)
        }
        // Weighted farthest-first representatives preserve disjoint optical modes.
        // Assign each measured location's mass to the closest retained location.
        let retained = all.indices.filter { weights[$0] >= weights[best]*0.0001 }
        var representatives = [best], nearest = [Double](repeating: .infinity, count: all.count)
        var owner = [Int](repeating: 0, count: all.count)
        while let latest = representatives.last {
            for i in retained {
                let d = distance(all[i].offsetMM, all[latest].offsetMM)
                if d < nearest[i] { nearest[i] = d; owner[i] = representatives.count-1 }
            }
            guard representatives.count < 8, let next = retained.max(by: {
                weights[$0]*nearest[$0]*nearest[$0] < weights[$1]*nearest[$1]*nearest[$1]
            }), nearest[next] > 0 else { break }
            representatives.append(next)
        }
        var compressed = representatives.map { Candidate(offsetMM: all[$0].offsetMM, profileScale: all[$0].profileScale, weight: 0) }
        let mass = retained.reduce(0) { $0+weights[$1] }
        for i in retained { compressed[owner[i]].weight += weights[i]/mass }
        return Result(offsetMM: mean(compressed), bestOffsetMM: peak, candidates: compressed,
                      strength: 0.85, usesLegacy: false, spreadMM: spread)
    }
}
