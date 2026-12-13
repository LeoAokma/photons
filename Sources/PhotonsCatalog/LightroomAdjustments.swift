import Foundation
import PhotonsCore

enum LightroomAdjustments {
    // Lightroom stores a Lua-like table. Treat it as data only. A mask/profile
    // can contain keys with the same spelling, so only read top-level scalars.
    private static func values(_ text: String) -> [String: String] {
        var fields: [String: String] = [:], depth = 0, part = ""
        var quote: Character?, escaped = false
        func save() {
            let pair = part.split(separator: "=", maxSplits: 1)
            if pair.count == 2 {
                fields[pair[0].trimmingCharacters(in: .whitespacesAndNewlines)] =
                    pair[1].trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
            }
            part = ""
        }
        for char in text {
            if let mark = quote {
                if escaped { escaped = false }
                else if char == "\\" { escaped = true }
                else if char == mark { quote = nil }
                if depth == 1 { part.append(char) }
                continue
            }
            switch char {
            case "\"", "'": quote = char
            case "{": depth += 1; part = ""; continue
            case "}":
                if depth == 1 { save(); return fields }
                depth -= 1
                continue
            case "," where depth == 1: save(); continue
            default: break
            }
            if depth == 1 { part.append(char) }
        }
        return [:]
    }

    static func convert(_ settings: String) -> EditModel {
        let fields = values(settings)
        func number(_ name: String, _ range: ClosedRange<Double> = -100...100) -> Double? {
            guard let field = fields[name], let n = Double(field), n.isFinite else { return nil }
            return min(range.upperBound, max(range.lowerBound, n))
        }
        var edit = EditModel.neutral
        edit.light.exposure = number("Exposure2012", -4...8) ?? 0
        edit.light.contrast = number("Contrast2012") ?? 0
        edit.light.highlights = number("Highlights2012") ?? 0
        edit.light.shadows = number("Shadows2012") ?? 0
        edit.light.whites = number("Whites2012") ?? 0
        edit.light.blacks = number("Blacks2012") ?? 0
        edit.color.saturation = number("Saturation") ?? 0
        edit.color.vibrance = number("Vibrance") ?? 0
        edit.effects.clarity = number("Clarity2012") ?? 0
        edit.effects.texture = number("Texture") ?? 0
        edit.effects.dehaze = number("Dehaze") ?? 0
        if fields["WhiteBalance"] == "Custom", let kelvin = fields["Temperature"].flatMap(Double.init),
           WhiteBalance.temperatureRange.contains(kelvin) {
            edit.light.temperature = kelvin
            edit.light.tint = number("Tint", WhiteBalance.tintRange)
        }
        if let left = number("CropLeft", 0...1), let top = number("CropTop", 0...1),
           let right = number("CropRight", 0...1), let bottom = number("CropBottom", 0...1),
           right > left, bottom > top {
            edit.geometry.cropRect = CropRect(left: left, top: top, right: right, bottom: bottom)
        }
        edit.geometry.rotationDegrees = -(number("CropAngle", -45...45) ?? 0)
        return edit
    }
}
