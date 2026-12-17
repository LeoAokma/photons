import Foundation

/// 658 — per-invocation overrides for `ExportPreset` fields that the batch CLI can set without
/// writing a new preset file. `apply(to:)` clamps each present value to `OutputSharpening`'s
/// ranges (amount 0…150, radius 0.5…3.0, masking 0…100) and leaves absent fields untouched.
///
/// Non-finite supplied values (`nan`, `±infinity`) are ignored: the corresponding field of the
/// preset keeps its previous value. (The CLI already rejects non-finite numbers at parse time;
/// this rule fixes the behaviour of the pure struct API.)
public struct ExportOverrides: Sendable, Equatable {
    public var sharpeningAmount: Double?
    public var sharpeningRadius: Double?
    public var sharpeningMasking: Double?
    public var resampling: ExportResampling?

    public init(sharpeningAmount: Double? = nil, sharpeningRadius: Double? = nil,
                sharpeningMasking: Double? = nil, resampling: ExportResampling? = nil) {
        self.sharpeningAmount = sharpeningAmount
        self.sharpeningRadius = sharpeningRadius
        self.sharpeningMasking = sharpeningMasking
        self.resampling = resampling
    }

    public var isEmpty: Bool {
        sharpeningAmount == nil && sharpeningRadius == nil
            && sharpeningMasking == nil && resampling == nil
    }

    public func apply(to preset: inout ExportPreset) {
        if sharpeningAmount != nil || sharpeningRadius != nil || sharpeningMasking != nil {
            var s = preset.outputSharpening
            if let v = sharpeningAmount, v.isFinite {
                s.amount = min(max(v, ExportSharpening.amountRange.lowerBound),
                               ExportSharpening.amountRange.upperBound)
            }
            if let v = sharpeningRadius, v.isFinite {
                s.radius = min(max(v, ExportSharpening.radiusRange.lowerBound),
                               ExportSharpening.radiusRange.upperBound)
            }
            if let v = sharpeningMasking, v.isFinite {
                s.masking = min(max(v, ExportSharpening.maskingRange.lowerBound),
                                ExportSharpening.maskingRange.upperBound)
            }
            preset.outputSharpening = s
        }
        if let r = resampling {
            preset.resampling = r
        }
    }
}
