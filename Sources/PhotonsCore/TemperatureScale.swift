import Foundation

/// Photographic white balance uses reciprocal megakelvin (mired) to approximate perceptual
/// changes along the blackbody locus. Both controls emphasize the region around daylight.
public enum TemperatureScale {

    /// The document's temperature range — the decoder's usable range, not Apple's header maximum.
    public static let kelvinRange: ClosedRange<Double> = 800...14000

    /// Slider travel: 0 = `kelvinRange.lowerBound`, 1 = `kelvinRange.upperBound`.
    public static let fractionRange: ClosedRange<Double> = 0...1

    /// One quantization step in mired. 1 mired is ~25 K at 5000 K and ~196 K at 14000 K — below the
    /// visible threshold at both ends, which is the standard the old 25 K linear step only met at
    /// the low end.
    public static let miredStep: Double = 1

    /// `10⁶ / K`, the one conversion.
    public static func mired(_ kelvin: Double) -> Double { 1_000_000 / kelvin }

    /// The mired value at the left end (800 K → 1250).
    public static var miredMax: Double { mired(kelvinRange.lowerBound) }
    /// The mired value at the right end (14000 K → 71.43).
    public static var miredMin: Double { mired(kelvinRange.upperBound) }

    // A smooth compression of the reciprocal-temperature tails keeps 3000–7000 K on
    // 58% of the track. The center and width are interaction choices in mired.
    private static let center = 200.0     // 5000 K
    private static let width = 25.0
    private static let warmEnd = asinh((miredMax - center) / width)
    private static let coolEnd = asinh((miredMin - center) / width)

    public static func fraction(forKelvin kelvin: Double) -> Double {
        guard kelvin.isFinite, kelvin > kelvinRange.lowerBound else { return 0 }
        guard kelvin < kelvinRange.upperBound else { return 1 }
        let coordinate = asinh((mired(kelvin) - center) / width)
        return (warmEnd - coordinate) / (warmEnd - coolEnd)
    }

    public static func kelvin(forFraction fraction: Double) -> Double {
        guard fraction.isFinite, fraction > 0 else { return kelvinRange.lowerBound }
        guard fraction < 1 else { return kelvinRange.upperBound }
        let coordinate = warmEnd - fraction * (warmEnd - coolEnd)
        return 1_000_000 / (center + width * sinh(coordinate))
    }

    /// Snap a Kelvin value onto the mired grid, then clamp it. The result is a whole Kelvin value so
    /// the document, its JSON and its `%.0f K` readout all spell the same number.
    ///
    /// Repeated quantization preserves the whole-Kelvin result, including the low-temperature
    /// end where one Kelvin spans more than one mired.
    public static func quantizedKelvin(_ kelvin: Double, step: Double = miredStep) -> Double {
        guard kelvin.isFinite else { return kelvinRange.lowerBound }
        let t = min(max(kelvin, kelvinRange.lowerBound), kelvinRange.upperBound)
        guard step > 0 else { return t }
        let m = (mired(t) / step).rounded() * step
        guard m > 0 else { return kelvinRange.upperBound }
        let k = 1_000_000 / m
        return min(max(k.rounded(), kelvinRange.lowerBound), kelvinRange.upperBound)
    }

    /// Are two Kelvin values within one quantization step of each other? Used where the contract is
    /// "same bucket", not "same number": preset matching and the as-shot fold.
    public static func isWithinOneStep(_ a: Double, _ b: Double, step: Double = miredStep) -> Bool {
        guard a.isFinite, b.isFinite, a > 0, b > 0 else { return false }
        return abs(mired(a) - mired(b)) <= step / 2
    }
}
