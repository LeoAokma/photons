import Foundation
import ImageIO
import PhotonsPanorama

/// All diagrams use the same physical lens coordinates as the bundled measurements.
struct LCCCreationExample {
    struct Plate: Identifiable {
        let id: UUID
        let position: CGPoint
        let rect: CGRect
        let image: CGImage
        var reading: String { String(format: "X %+.0f   Y %+.0f mm", position.x, position.y) }
    }
    let plates: [Plate]
    let examples: [Plate]
    let xs: [CGFloat]
    let ys: [CGFloat]
    let bounds: CGRect
    let falloff: CGImage
    let redShift: CGImage
    let bytes: Int
    static let bundled = Task.detached(priority: .userInitiated) { try LCCCreationExample() }

    init() throws {
        guard let url = LCCProfileStore.creationExampleURL else { throw CocoaError(.fileNoSuchFile) }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let profile = try LCCProfileCodec.decode(data)
        bytes = data.count
        let shots = try profile.captures(for: .landscape).map { c in
            guard let jpeg = c.thumbnail,
                  let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw CocoaError(.fileReadCorruptFile) }
            return Plate(id: c.id, position: CGPoint(x:c.shiftX, y:c.shiftY), rect: c.fieldRect, image: image)
        }
        plates = shots
        xs = Set(shots.map { $0.position.x }).sorted()
        ys = Set(shots.map { $0.position.y }).sorted(by: >)
        examples = try [CGPoint.zero, CGPoint(x:-25,y:45), CGPoint(x:25,y:0)].map { position in
            guard let shot = shots.first(where: { $0.position == position }) else { throw CocoaError(.fileReadCorruptFile) }
            return shot
        }
        let field = try LCCCorrectionField(profile: profile, orientation: .landscape)
        bounds = field.bounds
        let width = 256, height = Int((Double(width) * field.bounds.height / field.bounds.width).rounded())
        var light = [UInt8](), red = [UInt8]()
        light.reserveCapacity(width * height * 4)
        red.reserveCapacity(width * height * 4)
        for row in 0..<height {
            for column in 0..<width {
                let p = CGPoint(x: field.bounds.minX + (Double(column)+0.5)/Double(width)*field.bounds.width,
                                y: field.bounds.maxY - (Double(row)+0.5)/Double(height)*field.bounds.height)
                guard let gain = field.cameraGain(at: p) else {
                    light += [0,0,0,0]
                    red += [0,0,0,0]
                    continue
                }
                let green = (1/gain.y + 1/gain.w)/2
                let level = UInt8((240 - 216 * min(1, max(0, -log2(green)/6))).rounded())
                light += [level,level,level,255]
                let ratio = (1/gain.x)/green - 1
                let end = ratio < 0 ? SIMD3<Double>(17,134,141) : SIMD3<Double>(192,49,58)
                let rgb = SIMD3<Double>(repeating: 244) + (end - SIMD3<Double>(repeating: 244)) * min(1, abs(ratio)/0.20)
                red += [UInt8(rgb.x.rounded()), UInt8(rgb.y.rounded()), UInt8(rgb.z.rounded()), 255]
            }
        }
        func image(_ pixels: [UInt8]) throws -> CGImage {
            guard let provider = CGDataProvider(data: Data(pixels) as CFData),
                  let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                      provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            else { throw CocoaError(.fileReadCorruptFile) }
            return image
        }
        falloff = try image(light)
        redShift = try image(red)
    }

    func displayRect(_ plate: Plate, size: CGSize) -> CGRect {
        CGRect(x: (plate.rect.minX-bounds.minX)/bounds.width*size.width,
               y: (bounds.maxY-plate.rect.maxY)/bounds.height*size.height,
               width: plate.rect.width/bounds.width*size.width, height: plate.rect.height/bounds.height*size.height)
    }
}
