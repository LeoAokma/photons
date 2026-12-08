import Foundation
import PhotonsLocalization

/// Published dimensions of interchangeable photographic backs in the 5440 format class.
/// Sources and differences between manufacturers' tables are recorded in docs/reports/digital-back-sizes.md.
public struct DigitalBack: Identifiable, Sendable {
    public enum Brand: String, CaseIterable, Sendable {
        case phaseOne = "Phase One"
        case mamiyaLeaf = "Mamiya Leaf"
        case hasselblad = "Hasselblad"
    }

    public let id: LCCSensorFormat.Choice
    public let brand: Brand
    public let model: String
    public let width, height: Double
    private let aliases: [String]

    private init(_ id: LCCSensorFormat.Choice, _ brand: Brand, _ model: String,
                 _ width: Double, _ height: Double, _ aliases: [String] = []) {
        self.id = id
        self.brand = brand
        self.model = model
        self.width = width
        self.height = height
        self.aliases = aliases
    }

    public var title: String {
        let dimensions = String(format: "%.1f × %.1f mm", width, height)
        return L10n.tr("sensor.back.title", model, dimensions)
    }

    public static let all: [Self] = [
        .init(.iq4_150, .phaseOne, "IQ4 150MP", 53.4, 40.0, ["IQ4 150"]),
        .init(.iq4_150Achromatic, .phaseOne, "IQ4 150MP Achromatic", 53.4, 40.0, ["IQ4 150 Achromatic"]),
        .init(.iq4_100Tri, .phaseOne, "IQ4 100MP Trichromatic", 53.4, 40.0, ["IQ4 100 Trichromatic"]),
        .init(.iq3_100, .phaseOne, "IQ3 100MP", 53.4, 40.1, ["IQ3 100"]),
        .init(.iq3_100Achromatic, .phaseOne, "IQ3 100MP Achromatic", 53.4, 40.1, ["IQ3 100 Achromatic"]),
        .init(.iq3_100Tri, .phaseOne, "IQ3 100MP Trichromatic", 53.4, 40.1, ["IQ3 100 Trichromatic"]),
        .init(.iq3_80, .phaseOne, "IQ3 80MP", 53.7, 40.4, ["IQ380"]),
        .init(.iq3_60, .phaseOne, "IQ3 60MP", 53.9, 40.4, ["IQ360"]),
        .init(.iq280, .phaseOne, "IQ280", 53.7, 40.4, ["IQ2 80MP"]),
        .init(.iq260, .phaseOne, "IQ260", 53.9, 40.4, ["IQ2 60MP"]),
        .init(.iq260Achromatic, .phaseOne, "IQ260 Achromatic", 53.7, 40.3, ["IQ2 60MP Achromatic"]),
        .init(.iq1_100, .phaseOne, "IQ1 100MP", 53.4, 40.1, ["IQ1 100"]),
        .init(.iq180, .phaseOne, "IQ180", 53.7, 40.4, ["IQ1 80MP"]),
        .init(.iq160, .phaseOne, "IQ160", 53.9, 40.4, ["IQ1 60MP"]),
        .init(.p65Plus, .phaseOne, "P 65+", 53.9, 40.4, ["P65 Plus"]),
        .init(.credo80, .mamiyaLeaf, "Credo 80", 53.7, 40.3),
        .init(.credo80WS, .mamiyaLeaf, "Credo WS 80", 53.7, 40.3, ["Credo 80 WS"]),
        .init(.credo60, .mamiyaLeaf, "Credo 60", 53.9, 40.4),
        .init(.credo60WS, .mamiyaLeaf, "Credo WS 60", 53.9, 40.4, ["Credo 60 WS"]),
        .init(.aptus12, .mamiyaLeaf, "Aptus-II 12", 53.7, 40.3),
        .init(.aptus12R, .mamiyaLeaf, "Aptus-II 12R", 53.7, 40.3),
        .init(.afi12, .mamiyaLeaf, "AFi-II 12", 53.7, 40.3),
        .init(.dm80, .mamiyaLeaf, "DM80", 53.7, 40.3),
        .init(.h6d100, .hasselblad, "H6D-100c", 53.4, 40.0),
        .init(.h6d400, .hasselblad, "H6D-400c MS", 53.4, 40.0, ["H6D-400c"]),
        .init(.h5d60, .hasselblad, "H5D-60", 53.7, 40.2),
        .init(.h4d60, .hasselblad, "H4D-60", 53.7, 40.2)
    ]

    private static func key(_ name: String) -> String {
        name.uppercased().filter { $0.isLetter || $0.isNumber || $0 == "+" }
    }

    private static let byModel: [String: Self] = {
        var entries: [String: Self] = [:]
        for back in all {
            let brands = back.brand == .mamiyaLeaf ? ["", "Leaf", "Mamiya", back.brand.rawValue] : ["", back.brand.rawValue]
            for alias in [back.model] + back.aliases {
                for prefix in brands {
                    entries[key(prefix + alias)] = back
                }
            }
        }
        return entries
    }()

    public static func identify(_ camera: String) -> Self? {
        let model = camera.components(separatedBy: "/").first ?? camera
        return byModel[key(model)]
    }
}
