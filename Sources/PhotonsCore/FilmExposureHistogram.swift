import Foundation
import simd

/// Light arriving at the film stage in stops relative to 18% grey.
/// Store three extra stops at each end so a film exposure change can bring
/// samples back onto the axis without reading the picture again.
public struct FilmExposureHistogram: Codable, Sendable, Equatable {
    public static let range = -8.0 ... 8.0
    public static let binsPerStop = 16
    public static let binCount = Int(range.upperBound - range.lowerBound) * binsPerStop
    private static let padding = Int(FilmSettings.exposureRange.upperBound) * binsPerStop
    private static let storedCount = binCount + 2 * padding
    private let counts: [UInt32]

    public var sampleCount: Int { counts.reduce(0) { $0 + Int($1) } }

    public init(sample: LinearSample, lightGain: Float) {
        var bins = [UInt32](repeating: 0, count: Self.storedCount)
        guard lightGain.isFinite, lightGain > 0 else {
            counts = bins
            return
        }
        // Match film_color's input transform before HDR separation and stock lookup.
        let toRGB = RenderGraph.primariesMatrix(from: .working, to: .sRGB) * (1 / lightGain)
        let weights = SIMD3<Float>(ColorPrimaries.sRGB.luminanceWeights)
        let rgba = sample.rgba
        for i in stride(from: 0, to: rgba.count - rgba.count % 4, by: 4) {
            let alpha = rgba[i + 3]
            guard alpha.isFinite, alpha > 0, rgba[i] != HistogramSnapshot.excludedSample,
                  rgba[i].isFinite, rgba[i + 1].isFinite, rgba[i + 2].isFinite else { continue }
            let rgb = toRGB * SIMD4<Float>(Float(rgba[i]), Float(rgba[i + 1]), Float(rgba[i + 2]), 0)
            let y = simd_dot(weights, SIMD3(max(rgb.x, 0), max(rgb.y, 0), max(rgb.z, 0)))
            guard y.isFinite else { continue }
            guard y > 0 else {
                bins[0] += 1
                continue
            }
            let ev = log2(y) - log2(Float(0.18))
            let index = Self.storedCount / 2 + Int((ev * Float(Self.binsPerStop)).rounded())
            bins[min(max(index, 0), Self.storedCount - 1)] += 1
        }
        counts = bins
    }

    /// One stop moves the distribution 16 bins. Grey at 0 EV is bin 128.
    /// Values outside the visible range accumulate in its two end bins.
    public func bins(exposure: Double) -> [Int] {
        let range = FilmSettings.exposureRange
        let ev = exposure.isFinite ? min(max(exposure, range.lowerBound), range.upperBound) : 0
        let shift = Int((ev * Double(Self.binsPerStop)).rounded()) - Self.padding
        var visible = [Int](repeating: 0, count: Self.binCount)
        for (i, count) in counts.enumerated() where count > 0 {
            visible[min(max(i + shift, 0), Self.binCount - 1)] += Int(count)
        }
        return visible
    }
}
