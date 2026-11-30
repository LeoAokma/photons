import Foundation
import PhotonsLocalization

/// An optical-origin offset translates all frame centers together. Only when the
/// registered span exceeds the physical travel do we reconcile submillimetre errors
/// in the inferred millimetres. The registered pixel positions remain the originals.
struct LCCTravelConstraint {
    let horizontal: ClosedRange<Double>
    let vertical: ClosedRange<Double>
    let bounds: CGRect
    let centerAdjustments: [CGPoint]

    init(centers: [CGPoint], body: PanoramaCameraBody, orientation: PanoramaBodyOrientation,
         calibration: LCCEndStopCalibration?) throws {
        let bodyTravel = body.travel(at: orientation)
        let measured = body == .alpa12Max ? calibration?.travel.rotated(orientation) : nil
        func axis(_ values: [Double], negative: Double, positive: Double) -> (ClosedRange<Double>, [Double])? {
            guard values.allSatisfy(\.isFinite), let minimum = values.min(), let maximum = values.max() else { return nil }
            let low = maximum - positive, high = minimum + negative
            if low <= high { return (low...high, Array(repeating: 0, count: values.count)) }
            // Preserve the previous registration uncertainty of 0.75 mm per extreme.
            // It is an allowance for noisy measurements, never extra camera travel.
            guard low - high <= 1.5 else { return nil }
            let origin = (low + high) / 2
            return (origin...origin, values.map { value in
                min(positive, max(-negative, value - origin)) - (value - origin)
            })
        }
        guard let (x, dx) = axis(centers.map { Double($0.x) }, negative: min(bodyTravel.left, measured?.left ?? bodyTravel.left),
                                 positive: min(bodyTravel.right, measured?.right ?? bodyTravel.right)),
              let (y, dy) = axis(centers.map { Double($0.y) }, negative: min(bodyTravel.down, measured?.down ?? bodyTravel.down),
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
