import Foundation

/// Stable FilmLab identifiers shared by the asset names, edit documents and presets.
public enum FilmStock: String, Codable, CaseIterable, Sendable {
    case portra160 = "Portra160"
    case portra400 = "Portra400"
    case portra800 = "Portra800"
    case ektar100 = "Ektar100"
    case vision5203 = "5203"
    case vision5207 = "5207"
    case vision5213 = "5213"
    case vision5219 = "5219"
    case e100 = "E100"
    case rvp50 = "RVP50"
    case rdpIII = "RDPIII"
    case proImage100 = "ProImage100"
    case gold200 = "Gold200"
    case ultraMax400 = "UltraMax400"

    /// Only enable spatial filtering when the stock has measured response curves.
    public var supportsMTF: Bool { self != .proImage100 && self != .gold200 && self != .ultraMax400 }

    public var displayName: String {
        switch self {
        case .portra160: return "Kodak Portra 160"
        case .portra400: return "Kodak Portra 400"
        case .portra800: return "Kodak Portra 800"
        case .ektar100: return "Kodak Ektar 100"
        case .vision5203: return "Kodak VISION3 50D (5203)"
        case .vision5207: return "Kodak VISION3 250D (5207)"
        case .vision5213: return "Kodak VISION3 200T (5213)"
        case .vision5219: return "Kodak VISION3 500T (5219)"
        case .e100: return "Kodak Ektachrome E100"
        case .rvp50: return "Fujifilm Velvia 50"
        case .rdpIII: return "Fujifilm Provia 100F"
        case .proImage100: return "Kodak Pro Image 100"
        case .gold200: return "Kodak Gold 200"
        case .ultraMax400: return "Kodak UltraMax 400"
        }
    }

    public var iso: Int {
        switch self {
        case .rvp50, .vision5203: return 50
        case .ektar100, .e100, .rdpIII, .proImage100: return 100
        case .portra160: return 160
        case .vision5213, .gold200: return 200
        case .vision5207: return 250
        case .portra400, .ultraMax400: return 400
        case .vision5219: return 500
        case .portra800: return 800
        }
    }

    /// Shared by the runtime, the source vault and the app packaging tool.
    var tableNames: [String] {
        [rawValue + ".film"] + (supportsMTF ? [rawValue + ".mtf"] : [])
    }

    static let inventory = Set(allCases.flatMap(\.tableNames))
}

/// A guide in stops relative to the film exposure reference. Neither end
/// clamps the rendered image. See scripts/measure-film-latitude.py.
public struct FilmLatitude: Equatable, Sendable {
    public enum Source: Sendable {
        case measured, slideEstimate, negativeEstimate
    }

    public let stops: ClosedRange<Double>
    public let source: Source

    /// The negative density tables end while the response is still rising.
    public var openHighlights: Bool { source == .negativeEstimate }
}

extension FilmStock {
    public var latitude: FilmLatitude {
        switch self {
        case .rdpIII: return .init(stops: -3 ... 2.5, source: .measured)
        case .e100: return .init(stops: -2.8 ... 2.5, source: .slideEstimate)
        case .rvp50: return .init(stops: -2.7 ... 2.4, source: .slideEstimate)
        case .portra160, .portra800: return .init(stops: -3.5 ... 6.5, source: .negativeEstimate)
        case .portra400, .ektar100, .gold200: return .init(stops: -3.7 ... 6.5, source: .negativeEstimate)
        case .vision5203: return .init(stops: -4.5 ... 6.5, source: .negativeEstimate)
        case .vision5207, .vision5219: return .init(stops: -4.7 ... 6.5, source: .negativeEstimate)
        case .vision5213: return .init(stops: -4.2 ... 6.5, source: .negativeEstimate)
        case .proImage100: return .init(stops: -5 ... 5.7, source: .negativeEstimate)
        case .ultraMax400: return .init(stops: -4 ... 6.5, source: .negativeEstimate)
        }
    }
}
