import Foundation

/// The long edge of the finished picture maps to this virtual film size.
public enum FilmFormat: String, Codable, CaseIterable, Sendable {
    case aps = "APS"
    case film135 = "135"
    case sixByNine = "6x9"
    case fourByFive = "4x5"
    case eightByTen = "8x10"

    public var longEdgeMM: Double {
        switch self {
        case .aps: return 23.6
        case .film135: return 36
        case .sixByNine: return 84
        case .fourByFive: return 127
        case .eightByTen: return 254
        }
    }

    public var displayName: String { rawValue.replacingOccurrences(of: "x", with: "×") }
}

public struct FilmSettings: Equatable, Codable, Sendable {
    public static let identity = FilmSettings()
    public static let exposureRange = -3.0 ... 3.0

    public var stock: FilmStock? {
        didSet {
            if stock == nil {
                exposure = 0
                grain = false
                format = .film135
            }
            if stock?.supportsMTF != true { mtf = false }
        }
    }

    /// Expose the film by this many stops, then compensate by the opposite
    /// amount in linear light. The user's Light exposure remains independent.
    public var exposure: Double {
        didSet { exposure = stock == nil ? 0 : Self.clamped(exposure) }
    }

    public var mtf: Bool {
        didSet {
            if stock?.supportsMTF != true { mtf = false }
        }
    }

    /// The only active grain control. Requires a selected stock.
    public var grain: Bool {
        didSet {
            if stock == nil { grain = false }
        }
    }

    /// Keep the selection even while both spatial effects are switched off.
    public var format: FilmFormat {
        didSet {
            if stock == nil { format = .film135 }
        }
    }

    public var isIdentity: Bool { stock == nil }

    public init(stock: FilmStock? = nil, exposure: Double = 0, mtf: Bool = false,
                grain: Bool = false, format: FilmFormat = .film135) {
        self.stock = stock
        self.exposure = stock == nil ? 0 : Self.clamped(exposure)
        self.mtf = mtf && stock?.supportsMTF == true
        self.grain = grain && stock != nil
        self.format = stock == nil ? .film135 : format
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyCodingKey.self)
        self.init(stock: c.val("stock", FilmStock?.none), exposure: c.val("exposure", 0.0),
                  mtf: c.val("mtf", false), grain: c.val("grain", false),
                  format: c.val("format", FilmFormat.film135))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: AnyCodingKey.self)
        try c.encodeIfPresent(stock, forKey: AnyCodingKey("stock"))
        try c.encode(exposure, forKey: AnyCodingKey("exposure"))
        if mtf { try c.encode(true, forKey: AnyCodingKey("mtf")) }
        if grain { try c.encode(true, forKey: AnyCodingKey("grain")) }
        if format != .film135 { try c.encode(format, forKey: AnyCodingKey("format")) }
    }

    private static func clamped(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, exposureRange.lowerBound), exposureRange.upperBound)
    }
}
