import Foundation

/// A source's physical footprint before subtracting the trial optical origin, and
/// the measured calibration rectangles in that same orientation.
struct LCCProfileFootprint {
    let rect: CGRect
    let allowsFit: Bool
    let region: LCCCoverageRegion

    init(center: CGPoint, size: CGSize, region: LCCCoverageRegion, allowsFit: Bool = true) {
        self.allowsFit = allowsFit
        rect = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                      width: size.width, height: size.height)
        self.region = region
    }

    static let maximumScale = 1.01

    /// Bound the search grid before scoring. A feasible optical origin can lie in a strip
    /// much narrower than a single coarse-search step when both frame edges reach a stop.
    static func possibleOrigins(for frames: [Self], x: ClosedRange<Double>, y: ClosedRange<Double>)
        -> (x: ClosedRange<Double>, y: ClosedRange<Double>)? {
        var left = x.lowerBound, right = x.upperBound, bottom = y.lowerBound, top = y.upperBound
        let allowsFit = frames.allSatisfy(\.allowsFit)
        func outer(_ edge: CGFloat, direction: CGFloat) -> CGFloat {
            guard allowsFit else { return edge }
            return edge + direction * min(LCCTravelConstraint.stopToleranceMM, max(0, direction * edge) * (maximumScale - 1))
        }
        for frame in frames {
            let atlas = frame.region.rectangles.reduce(CGRect.null) { $0.union($1) }
            guard !atlas.isNull else { return nil }
            left = max(left, frame.rect.maxX - outer(atlas.maxX, direction: 1))
            right = min(right, frame.rect.minX - outer(atlas.minX, direction: -1))
            bottom = max(bottom, frame.rect.maxY - outer(atlas.maxY, direction: 1))
            top = min(top, frame.rect.minY - outer(atlas.minY, direction: -1))
        }
        return left <= right && bottom <= top ? (left...right, bottom...top) : nil
    }

    static func scale(for frames: [Self], offset: CGPoint) -> Double {
        coveringScale(for: frames, offset: offset) ?? 1
    }

    /// Keep a single optical magnification for every contributor, about the lens axis.
    /// A fit is usable only if real measurements cover every transformed footprint.
    static func coveringScale(for frames: [Self], offset: CGPoint) -> Double? {
        let required = frames.map { $0.rect.offsetBy(dx: -offset.x, dy: -offset.y) }
        func covers(_ scale: Double, tolerance: CGFloat = 0) -> Bool {
            let inverse = CGAffineTransform(scaleX: 1 / scale, y: 1 / scale)
            return zip(frames, required).allSatisfy { frame, rect in frame.region.covers(rect.applying(inverse), tolerance: tolerance) }
        }
        guard !covers(1, tolerance: 1e-8) else { return 1 }
        guard frames.allSatisfy(\.allowsFit) else { return nil }
        let extent = required.reduce(0.0) { previous, rect in
            max(previous, abs(rect.minX), abs(rect.maxX), abs(rect.minY), abs(rect.maxY))
        }
        // The sampling displacement at the most distant used edge is extent * (1 - 1 / scale).
        let tolerance = LCCTravelConstraint.stopToleranceMM
        let upper = extent > tolerance ? min(maximumScale, extent / (extent - tolerance)) : maximumScale
        // Coverage can change only when a photo edge crosses a measured rectangle edge.
        // Off-axis footprints move toward the axis while shrinking in sample space: a
        // narrow valid interval can end before the maximum scale touches another gap.
        var contacts: Set<Double> = [upper]
        func addContacts(_ near: CGFloat, _ far: CGFloat, at measured: CGFloat) {
            guard measured != 0 else { return }
            for ratio in [near / measured, far / measured] where ratio > 1 && ratio <= upper {
                contacts.insert(ratio)
            }
        }
        for (frame, rect) in zip(frames, required) {
            for measured in frame.region.rectangles {
                addContacts(rect.minX, rect.maxX, at: measured.minX)
                addContacts(rect.minX, rect.maxX, at: measured.maxX)
                addContacts(rect.minY, rect.maxY, at: measured.minY)
                addContacts(rect.minY, rect.maxY, at: measured.maxY)
            }
        }
        for contact in contacts.sorted() {
            if covers(contact) { return contact }
            let rounded = min(upper, contact.nextUp)
            if rounded > contact, covers(rounded) { return rounded }
        }
        return nil
    }

    static func sample(_ point: CGPoint, atScale scale: Double) -> CGPoint {
        CGPoint(x: point.x / scale, y: point.y / scale)
    }
}
