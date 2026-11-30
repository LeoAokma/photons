import Foundation
import PhotonsLocalization

/// An optical-origin offset translates all frame centers together. Only when the
/// registered span exceeds the physical travel do we reconcile submillimetre errors
/// in the inferred millimetres. The registered pixel positions remain the originals.
struct LCCTravelConstraint {
    /// Maximum physical play at an individual moving stop, in millimetres.
    static let stopToleranceMM = 0.3

    let horizontal: ClosedRange<Double>
    let vertical: ClosedRange<Double>
    let bounds: CGRect
    let centerAdjustments: [CGPoint]

    init(centers: [CGPoint], body: PanoramaCameraBody, orientation: PanoramaBodyOrientation,
         calibration: LCCEndStopCalibration?, extraHalfSpans: [CGSize]? = nil) throws {
        let bodyTravel = body.travel(at: orientation)
        let measured = body == .alpa12Max ? calibration?.travel.rotated(orientation) : nil
        let margins = extraHalfSpans ?? Array(repeating:.zero,count:centers.count)
        func axis(_ values: [Double], margins: [Double], negative: Double, positive: Double) -> (ClosedRange<Double>, [Double])? {
            guard !values.isEmpty, values.count == margins.count, values.allSatisfy(\.isFinite),
                  margins.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
            var intervals: [ClosedRange<Double>] = []
            for (center, margin) in zip(values, margins) {
                let low = center + margin - positive
                let high = center - margin + negative
                if low <= high {
                    intervals.append(low...high)
                } else {
                    // A flattened 1:1 stitch already includes the distance swept by the back.
                    // Share excess span between its moving stops; a fixed stop contributes no play.
                    let first = low - (positive > 0 ? Self.stopToleranceMM : 0)
                    let last = high + (negative > 0 ? Self.stopToleranceMM : 0)
                    guard first <= last + 1e-9 else { return nil }
                    let balanced = first > last ? (first + last) / 2 : min(last, max(first, (low + high) / 2))
                    intervals.append(balanced...balanced)
                }
            }
            let low = intervals.map(\.lowerBound).max()!, high = intervals.map(\.upperBound).min()!
            if low <= high { return (low...high, Array(repeating: 0, count: values.count)) }
            // Preserve the previous registration uncertainty of 0.75 mm per extreme.
            // It is an allowance for noisy measurements, never extra camera travel.
            guard low - high <= 1.5 else { return nil }
            let origin = (low + high) / 2
            return (origin...origin, intervals.map { interval in
                origin - min(interval.upperBound,max(interval.lowerBound,origin))
            })
        }
        guard let (x, dx) = axis(centers.map { Double($0.x) }, margins:margins.map { Double($0.width) }, negative: min(bodyTravel.left, measured?.left ?? bodyTravel.left),
                                 positive: min(bodyTravel.right, measured?.right ?? bodyTravel.right)),
              let (y, dy) = axis(centers.map { Double($0.y) }, margins:margins.map { Double($0.height) }, negative: min(bodyTravel.down, measured?.down ?? bodyTravel.down),
                                 positive: min(bodyTravel.up, measured?.up ?? bodyTravel.up)) else {
            throw PanoramaFailure(L10n.tr("cd505be730c2",body.name,String(orientation.rawValue)))
        }
        horizontal = x
        vertical = y
        bounds = CGRect(x:x.lowerBound,y:y.lowerBound,width:x.upperBound-x.lowerBound,height:y.upperBound-y.lowerBound)
        centerAdjustments = zip(dx,dy).map { CGPoint(x:$0,y:$1) }
    }

    func constrained(_ offset: CGPoint) -> CGPoint {
        CGPoint(x:min(horizontal.upperBound,max(horizontal.lowerBound,offset.x)),y:min(vertical.upperBound,max(vertical.lowerBound,offset.y)))
    }
}

extension PanoramaPlan {
    func registeredShiftCenter(_ index: Int, sensor: SensorSize) -> CGPoint {
        let rect = sensorRect(index)
        return CGPoint(x:(rect.midX-size.width/2)*sensor.width/rect.width,
                       y:(size.height/2-rect.midY)*sensor.height/rect.height)
    }

    public func relativeShiftCenter(_ index: Int, sensor: SensorSize) -> CGPoint {
        let p = registeredShiftCenter(index,sensor:sensor)
        let delta = lccState?.centerAdjustments?[index] ?? .zero
        return CGPoint(x:p.x+delta.x,y:p.y+delta.y)
    }
}
