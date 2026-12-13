import Foundation

/// In the black part of a physical cutoff there is no usable photometry. The
/// boundary can still locate the optical axis if the measured field supports a
/// circular contour. All positions here are sensor millimetres, right and up.
enum LCCOcclusionGeometry {
    struct Circle {
        let center: CGPoint
        let radius: Double
        func error(_ p: CGPoint, offset: CGPoint) -> Double {
            hypot(p.x-offset.x-center.x, p.y-offset.y-center.y) - radius
        }
    }

    struct Boundary {
        var points = [CGPoint]()
        var excluded = Set<Int>()
    }

    static func boundary(green: [Double], width: Int, height: Int, sensor: SensorSize) -> Boundary {
        var result = Boundary()
        let reference = median(green.filter { $0.isFinite && $0 > 0 })
        guard reference > 0.005 else { return result }
        // Require a corner-connected dark core. Use crossings, never the level of
        // the black pixels, to constrain the center. Reject single straight edges.
        let cutoff = reference / 64
        for right in [false, true] {
            for bottom in [false, true] {
                func index(_ x: Int, _ y: Int) -> Int {
                    (bottom ? height-1-y : y)*width + (right ? width-1-x : x)
                }
                guard green[index(0,0)] < reference / 256 else { continue }
                func point(_ x: Double, _ y: Double) -> CGPoint {
                    let u = (x+0.5)/Double(width)-0.5, v = (y+0.5)/Double(height)-0.5
                    return CGPoint(x:(right ? -u : u)*sensor.width, y:(bottom ? v : -v)*sensor.height)
                }
                func crossings(vertical: Bool) -> [CGPoint] {
                    var points = [CGPoint]()
                    let length = vertical ? height : width
                    for line in 0..<(vertical ? width : height)/2 {
                        func at(_ n: Int) -> Int { vertical ? index(line,n) : index(n,line) }
                        guard green[at(0)] < cutoff else { break }
                        var n = 0
                        while n < length/2 && green[at(n)] < cutoff {
                            result.excluded.insert(at(n))
                            n += 1
                        }
                        // A hard diagonal scene edge can approximate a short arc.
                        // Require an actual falloff band on the illuminated side.
                        guard n < length/2, green[at(n)] <= 8*cutoff,
                              green[at(min(length-1, n+3))] >= 4*cutoff else { continue }
                        let a = log2(max(green[at(n-1)], cutoff/64) / cutoff)
                        let b = log2(green[at(n)] / cutoff)
                        let position = Double(n-1) - a/(b-a)
                        guard position.isFinite else { continue }
                        points.append(vertical ? point(Double(line),position) : point(position,Double(line)))
                    }
                    return points
                }
                let columns = crossings(vertical:true), rows = crossings(vertical:false)
                if columns.count >= 5, rows.count >= 5 { result.points += columns + rows }
            }
        }
        return result
    }

    /// Fit the radius on the calibration plates. Estimating both radius and
    /// center from one short photographed arc is poorly conditioned.
    static func measuredCircle(field: LCCOrientedField, cancellation: PanoramaCancellation) throws -> Circle? {
        let bounds = field.region.rectangles.reduce(CGRect.null) { $0.union($1) }
        guard bounds.contains(CGPoint.zero), let origin = field.gain(at:.zero), origin.y > 0 else { return nil }
        let limit = min(200, hypot(bounds.width, bounds.height))
        var hits = [CGPoint]()
        for angle in 0..<360 {
            if angle.isMultiple(of:16) { try cancellation.check() }
            let radians = Double(angle) * .pi/180, dx = cos(radians), dy = sin(radians)
            var previous = 0.0
            for r in stride(from:0.5, through:limit, by:0.5) {
                guard let gain = field.gain(at:CGPoint(x:r*dx,y:r*dy)) else { break }
                let ev = log2(gain.y/origin.y)
                if ev >= 6 {
                    let radius = r - 0.5*(ev-6)/(ev-previous)
                    hits.append(CGPoint(x:dx*radius,y:dy*radius))
                    break
                }
                previous = ev
            }
        }
        guard hits.count >= 30,
              let fit = leastSquares(hits.map { [2*$0.x, 2*$0.y, 1] }, hits.map { $0.x*$0.x + $0.y*$0.y }) else { return nil }
        let bias = hypot(fit[0],fit[1]), radius = sqrt(fit[2] + bias*bias)
        guard radius.isFinite, radius > 0, bias <= 0.05*radius else { return nil }
        let circle = Circle(center:CGPoint(x:fit[0], y:fit[1]), radius:radius)
        let rms = sqrt(hits.reduce(0.0) { $0 + pow(circle.error($1, offset:.zero),2) } / Double(hits.count))
        return rms <= 0.5 ? circle : nil
    }

    static func solve(_ boundary: Boundary, field: LCCOrientedField, footprint: LCCProfileFootprint,
                      xRange: ClosedRange<Double>, yRange: ClosedRange<Double>,
                      cancellation: PanoramaCancellation) throws -> CGPoint? {
        guard !boundary.points.isEmpty, let circle = try measuredCircle(field:field,cancellation:cancellation) else { return nil }
        var best = CGPoint.zero, error = Double.infinity
        for step in [1.0, 0.2, 0.05] {
            func axis(_ range: ClosedRange<Double>, around p: Double) -> [Double] {
                let low = step == 1 ? range.lowerBound : max(range.lowerBound, p-1)
                let high = step == 1 ? range.upperBound : min(range.upperBound, p+1)
                let n = min(120, max(1, Int(ceil((high-low)/step))))
                return (0...n).map { low + (high-low)*Double($0)/Double(n) }
            }
            let xs = axis(xRange,around:best.x), ys = axis(yRange,around:best.y)
            for y in ys {
                try cancellation.check()
                for x in xs {
                    let offset = CGPoint(x:x,y:y)
                    let loss = boundary.points.reduce(0.0) { $0 + pow(circle.error($1,offset:offset),2) }
                    if loss < error, LCCProfileFootprint.coveringScale(for:[footprint],offset:offset) == 1 {
                        best = offset
                        error = loss
                    }
                }
            }
            guard error.isFinite else { return nil }
        }
        // Also require a measured cutoff at this azimuth. A circular fit alone
        // could extrapolate into a bright part of an asymmetric profile.
        let hits = boundary.points.filter { p in
            guard let g = field.gain(at:CGPoint(x:p.x-best.x,y:p.y-best.y)) else { return false }
            return (3...9).contains(log2(g.y))
        }
        guard hits.count * 5 >= boundary.points.count * 4,
              sqrt(error/Double(boundary.points.count)) <= 0.65 else { return nil }
        return best
    }
}
