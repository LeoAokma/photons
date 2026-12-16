import XCTest
import CoreGraphics
import CryptoKit
import ImageIO
import PhotonsCore
@testable import PhotonsExport

/// 619 — PQ/HLG 导出只读 `linear`，所以水印必须把同一张掩膜也混进 linear 的 RGB；
/// 默认路径（增益图 / SDR）逐位保持 180 的契约。
final class WatermarkHDR619Tests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-watermark-hdr619-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    // MARK: - fixture

    /// 渐变 `(x/W, y/H, x*y/(W*H))`，alpha 1，Display P3；带同尺寸 linear 伴随图：
    /// 中心 1/4 区域乘 3，制造真实 headroom；右下角（默认水印位置）的 linear 值 ≤ 1。
    private func fixture(width: Int = 640, height: Int = 480) -> DisplayImage {
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let u = Double(x) / Double(width)
                let v = Double(y) / Double(height)
                let o = (y * width + x) * 4
                rgba[o] = Float16(u)
                rgba[o + 1] = Float16(v)
                rgba[o + 2] = Float16(u * v)
                rgba[o + 3] = 1
            }
        }
        var linear = [Float16](repeating: 0, count: width * height * 4)
        let x0 = width / 4, x1 = width * 3 / 4
        let y0 = height / 4, y1 = height * 3 / 4
        for y in 0..<height {
            for x in 0..<width {
                let o = (y * width + x) * 4
                let boost = (x >= x0 && x < x1 && y >= y0 && y < y1) ? 3.0 : 1.0
                linear[o] = Float16(srgbToLinear(Double(rgba[o])) * boost)
                linear[o + 1] = Float16(srgbToLinear(Double(rgba[o + 1])) * boost)
                linear[o + 2] = Float16(srgbToLinear(Double(rgba[o + 2])) * boost)
                linear[o + 3] = 1
            }
        }
        return DisplayImage(width: width, height: height, rgba: rgba,
                            primaries: .displayP3, bitDepth: 8,
                            linear: LinearPixels(width: width, height: height,
                                                 rgba: linear, primaries: .displayP3))
    }

    private func srgbToLinear(_ v: Double) -> Double {
        v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    private func freshDirectory(_ name: String) throws -> URL {
        let url = scratch.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func hdrPNGPreset(kind: HDRKind, text: String) throws -> ExportPreset {
        try ExportPreset(format: .png, quality: 1.0, bitDepth: 16,
                         colorSpace: .displayP3, hdrKind: kind,
                         sizingMode: .original, metadataLevel: .none,
                         watermarkText: text, watermarkPosition: .bottomRight,
                         watermarkOpacity: 60).validated()
    }

    @discardableResult
    private func export(_ preset: ExportPreset, _ image: DisplayImage,
                        from directory: URL, name: String) throws -> URL {
        let report = BatchExporter.run(items: [ExportItem(id: "i", name: name)],
                                       preset: preset, outputDirectory: directory,
                                       render: { _, _ in image })
        return try XCTUnwrap(report.written.first?.fileURL,
                             "batch did not write: \(report.failures.map { $0.error ?? "?" })")
    }

    private func sha256(_ url: URL) throws -> String {
        try SHA256.hash(data: Data(contentsOf: url))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// Raw 16-bit codes, drawn in the file's own colour space (identity — no colour management).
    private func codes(_ url: URL) throws -> (w: Int, h: Int, buf: [UInt16]) {
        let src = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let cg = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
        let cs = try XCTUnwrap(cg.colorSpace, "no colour space in \(url.lastPathComponent)")
        let w = cg.width, h = cg.height
        var buf = [UInt16](repeating: 0, count: w * h * 4)
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
            | CGBitmapInfo.byteOrder16Little.rawValue
        try buf.withUnsafeMutableBytes { raw in
            let ctx = try XCTUnwrap(CGContext(data: raw.baseAddress, width: w, height: h,
                                              bitsPerComponent: 16, bytesPerRow: w * 8,
                                              space: cs, bitmapInfo: info))
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return (w, h, buf)
    }

    private func sameBits(_ a: [Float16], _ b: [Float16]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0.bitPattern == $1.bitPattern }
    }

    // MARK: - 1. default keeps linear untouched

    func testDefaultApplyLeavesLinearByteIdentical() throws {
        let image = fixture()
        let inputLinear = try XCTUnwrap(image.linear)
        let plan = try XCTUnwrap(Watermark.plan(for: image.size, text: "WM",
                                               position: .bottomRight, opacity: 60))
        let marked = Watermark.apply(image, plan)
        let outputLinear = try XCTUnwrap(marked.linear)
        let same = inputLinear.width == outputLinear.width
            && inputLinear.height == outputLinear.height
            && sameBits(inputLinear.rgba, outputLinear.rgba)
        print("619.1 default linear identical \(same) · rgba changed "
              + "\(!sameBits(image.rgba, marked.rgba))")
        XCTAssertTrue(same, "默认 apply 必须逐位透传 linear")
        XCTAssertFalse(sameBits(image.rgba, marked.rgba), "默认路径仍要画 rgba")
    }

    // MARK: - 2. blendLinear touches only the text rect

    func testBlendLinearTouchesOnlyTheTextRectInLinear() throws {
        let image = fixture()
        let inputLinear = try XCTUnwrap(image.linear)
        let plan = try XCTUnwrap(Watermark.plan(for: image.size, text: "WM",
                                               position: .bottomRight, opacity: 60))
        let defaultMarked = Watermark.apply(image, plan, blendLinear: false)
        let marked = Watermark.apply(image, plan, blendLinear: true)
        let outputLinear = try XCTUnwrap(marked.linear)

        XCTAssertTrue(sameBits(defaultMarked.rgba, marked.rgba),
                      "blendLinear 不能改变 rgba 的混合结果")

        let rect = plan.textRect
        let x0 = Int(rect.minX), y0 = Int(rect.minY)
        let x1 = Int(rect.maxX), y1 = Int(rect.maxY)
        let w = image.width, h = image.height
        XCTAssertEqual(outputLinear.width, w)
        XCTAssertEqual(outputLinear.height, h)

        var outsideChanged = 0
        var insideIncreased = 0
        var alphaChanged = 0
        for y in 0..<h {
            for x in 0..<w {
                let o = (y * w + x) * 4
                let inside = x >= x0 && x < x1 && y >= y0 && y < y1
                if !inside {
                    for c in 0..<4 where outputLinear.rgba[o + c].bitPattern
                        != inputLinear.rgba[o + c].bitPattern {
                        outsideChanged += 1
                    }
                } else {
                    var grew = false
                    for c in 0..<3 {
                        if Float(outputLinear.rgba[o + c]) > Float(inputLinear.rgba[o + c]) {
                            grew = true
                        }
                    }
                    if grew { insideIncreased += 1 }
                }
                if outputLinear.rgba[o + 3].bitPattern != inputLinear.rgba[o + 3].bitPattern {
                    alphaChanged += 1
                }
            }
        }
        print("619.2 textRect \(rect) · outsideChanged \(outsideChanged) "
              + "· insideIncreased \(insideIncreased) · alphaChanged \(alphaChanged)")
        XCTAssertEqual(outsideChanged, 0, "linear 在 textRect 之外必须逐位不变")
        XCTAssertGreaterThan(insideIncreased, 0, "linear 在 textRect 内必须被朝 1.0 混合")
        XCTAssertEqual(alphaChanged, 0, "linear 的 alpha 通道不动")
    }

    // MARK: - 3. PQ / HLG exports carry the visible watermark

    func testPQAndHLGExportsNowCarryTheWatermark() throws {
        let image = fixture()
        let plan = try XCTUnwrap(Watermark.plan(for: image.size, text: "WM",
                                               position: .bottomRight, opacity: 60))
        let rect = plan.textRect
        let x0 = Int(rect.minX), y0 = Int(rect.minY)
        let x1 = Int(rect.maxX), y1 = Int(rect.maxY)

        for kind in [HDRKind.pq, HDRKind.hlg] {
            let plainPreset = try hdrPNGPreset(kind: kind, text: "")
            let markedPreset = try hdrPNGPreset(kind: kind, text: "WM")
            let plainURL = try export(plainPreset, image,
                                      from: try freshDirectory("\(kind.rawValue)-plain"),
                                      name: "plain")
            let markedURL = try export(markedPreset, image,
                                       from: try freshDirectory("\(kind.rawValue)-marked"),
                                       name: "marked")
            let plainSHA = try sha256(plainURL)
            let markedSHA = try sha256(markedURL)
            XCTAssertNotEqual(plainSHA, markedSHA, "\(kind.rawValue) 带水印与不带水印必须不同")

            let plain = try codes(plainURL)
            let marked = try codes(markedURL)
            XCTAssertEqual(plain.w, marked.w)
            XCTAssertEqual(plain.h, marked.h)
            var insideChanged = 0
            var totalChanged = 0
            for y in 0..<plain.h {
                for x in 0..<plain.w {
                    let o = (y * plain.w + x) * 4
                    let changed = plain.buf[o] != marked.buf[o]
                        || plain.buf[o + 1] != marked.buf[o + 1]
                        || plain.buf[o + 2] != marked.buf[o + 2]
                        || plain.buf[o + 3] != marked.buf[o + 3]
                    guard changed else { continue }
                    totalChanged += 1
                    if x >= x0 && x < x1 && y >= y0 && y < y1 { insideChanged += 1 }
                }
            }
            print("619.3 \(kind.rawValue) plainSHA \(plainSHA) · markedSHA \(markedSHA) "
                  + "· insideChanged \(insideChanged) · totalChanged \(totalChanged)")
            XCTAssertGreaterThan(insideChanged, 0,
                                 "\(kind.rawValue) 文字矩形内必须有像素差异")
        }
    }
}
