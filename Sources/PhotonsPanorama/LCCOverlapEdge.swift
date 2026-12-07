import Foundation

/// One edge of a plate, measured against a particular overlapping plate in lens coordinates.
/// The inset varies along the edge so a partially blocked corner does not trim a whole row.
struct LCCOverlapEdge {
    enum Side: String, Codable, CaseIterable { case left, right, bottom, top
        var horizontal: Bool { self == .bottom || self == .top }
        func distance(_ p: CGPoint, in r: CGRect) -> Double {
            switch self {
            case .left: return p.x - r.minX
            case .right: return r.maxX - p.x
            case .bottom: return p.y - r.minY
            case .top: return r.maxY - p.y
            }
        }
        func point(along t: Double, depth: Double, in r: CGRect) -> CGPoint {
            switch self {
            case .left: return CGPoint(x:r.minX + depth, y:t)
            case .right: return CGPoint(x:r.maxX - depth, y:t)
            case .bottom: return CGPoint(x:t, y:r.minY + depth)
            case .top: return CGPoint(x:t, y:r.maxY - depth)
            }
        }
    }

    let side: Side
    let witness: LCCSampler
    let span: ClosedRange<Double>
    let depths: [Double]

    init?(saved: LCCOverlapSelection.Edge, plate: LCCSampler, witness: LCCSampler) {
        let rect = plate.capture.fieldRect
        let overlap = rect.intersection(witness.capture.fieldRect)
        guard !overlap.isEmpty else { return nil }
        let side = saved.side
        let span: ClosedRange<Double> = side.horizontal
            ? Double(overlap.minX)...Double(overlap.maxX) : Double(overlap.minY)...Double(overlap.maxY)
        let size = side.horizontal ? rect.height : rect.width
        guard saved.depths.count == max(2, Int(ceil(span.upperBound - span.lowerBound))),
              saved.depths.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= size }) else { return nil }
        self.side = side
        self.witness = witness
        self.span = span
        depths = saved.depths
    }

    /// Estimate a single exposure ratio from brighter paired patches inside the overlap.
    /// It is used to identify a deficit only; the original channel measurements are blended.
    static func exposureRatio(_ plate: LCCSampler, to witness: LCCSampler, overlap: CGRect) -> Double? {
        var pairs: [(strength: Double, ratio: Double)] = []
        for row in 0..<7 {
            for column in 0..<7 {
                let p = CGPoint(x: overlap.minX + overlap.width * (Double(column) + 1) / 8,
                                y: overlap.minY + overlap.height * (Double(row) + 1) / 8)
                guard let a = plate.green(p), let b = witness.green(p), a > 0, b > 0 else { continue }
                pairs.append((strength: a * b, ratio: a / b))
            }
        }
        guard pairs.count >= 5 else { return nil }
        let brighter = pairs.sorted { $0.strength > $1.strength }.prefix((pairs.count + 1) / 2)
        let ratios = brighter.map(\.ratio).sorted()
        return ratios[ratios.count / 2]
    }

    init?(side: Side, plate: LCCSampler, witness: LCCSampler, overlap: CGRect, exposureRatio: Double) {
        let rect = plate.capture.fieldRect
        let normalSize = side.horizontal ? rect.height : rect.width
        let cells = side.horizontal ? plate.grid.height : plate.grid.width
        let step = max(0.15, normalSize / Double(cells))
        let span: ClosedRange<Double> = side.horizontal
            ? Double(overlap.minX)...Double(overlap.maxX) : Double(overlap.minY)...Double(overlap.maxY)
        let cornerA = CGPoint(x:overlap.minX, y:overlap.minY)
        let cornerB = CGPoint(x:overlap.maxX, y:overlap.maxY)
        let a = side.distance(cornerA, in:rect), b = side.distance(cornerB, in:rect)
        let start = max(step / 2, min(a, b) + 0.00001)
        let end = min(normalSize / 2, max(a, b) - 0.00001)
        guard end - start >= step else { return nil }

        let lanes = max(2, Int(ceil(span.upperBound - span.lowerBound)))
        var measured = [Double](repeating:0, count:lanes)
        for lane in measured.indices {
            let t = span.lowerBound + (Double(lane) + 0.5) / Double(lanes) * (span.upperBound - span.lowerBound)
            var depth = start
            while depth + step <= end {
                let p = side.point(along:t, depth:depth, in:rect)
                guard let dark = plate.green(p), let other = witness.green(p),
                      dark < 0.75 * exposureRatio * other else { break }
                // A constant exposure difference cancels in the cross-ratio. Requiring the
                // plate itself to recover also prevents a dark patch in the witness farther
                // inward from being mistaken for an obstruction at this plate's edge.
                let blocked = [1.0, 3.0, 8.0].contains { distance in
                    let q = side.point(along:t, depth:min(end, depth + max(step, distance)), in:rect)
                    guard let inner = plate.green(q), inner > 0, dark < 0.75 * inner,
                          let otherInner = witness.green(q), otherInner > 0 else { return false }
                    return dark * otherInner < 0.75 * inner * other
                }
                guard blocked else { break }
                measured[lane] = depth + step
                depth += step
            }
        }
        guard measured.contains(where:{ $0 > 0 }) else { return nil }
        self.side = side
        self.witness = witness
        self.span = span
        self.depths = measured
    }

    /// Distance to the first usable measurement. A witness is eligible only where it
    /// actually has four positive channel readings (RGB duplicates its green channel).
    func clearance(at p: CGPoint, in rect: CGRect, current: Double) -> Double {
        let t = side.horizontal ? p.x : p.y
        guard span.contains(t) else { return current }
        let lane = min(Double(depths.count - 1), max(0,
            (t - span.lowerBound) / (span.upperBound - span.lowerBound) * Double(depths.count) - 0.5))
        let lo = Int(lane), hi = min(lo + 1, depths.count - 1)
        let inset = depths[lo] + (depths[hi] - depths[lo]) * (lane - Double(lo))
        let distance = side.distance(p, in:rect) - inset
        guard inset > 0, distance < current, let c = witness.rgb(p),
              c.x > 0, c.y > 0, c.z > 0, c.w > 0 else { return current }
        return distance
    }
}
