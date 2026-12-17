/// The rungs a decode scale may take: the smallest rung ≥ target is used. Denser above 0.25 so a
/// 6000 px export of a 60 MP frame asks for 0.75 instead of a full-scale decode.
public enum DecodeScaleLadder {
    public static let rungs: [Double] = [0.0625, 0.125, 0.25, 0.375, 0.5, 0.75, 1.0]

    /// First rung ≥ target (clamped to 0.0625…1.0 for out-of-range targets).
    public static func rung(atLeast target: Double) -> Float {
        if target <= rungs[0] { return Float(rungs[0]) }
        if target >= 1 { return Float(1) }
        return Float(rungs.first { $0 >= target }!)
    }
}
