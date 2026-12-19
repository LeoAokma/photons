import XCTest
import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Compression
import CryptoKit
import PhotonsCore
import PhotonsCatalog

/// 783 — `photonsctl panorama stitch` end to end: linear DNG output, three projections,
/// argument rejection, library import/develop and the explicit panorama identity label.
final class PanoramaCliTests: XCTestCase {

    private var workDir: URL!

    private var photonsctlURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()        // Tests/PhotonsCatalogTests
            .deletingLastPathComponent()        // Tests
            .deletingLastPathComponent()        // worktree
            .appendingPathComponent(".build/debug/photonsctl")
    }

    override func setUpWithError() throws {
        let bin = photonsctlURL
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: bin.path),
                      "expected built binary at \(bin.path)")
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-pano-cli-783-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let workDir { try? FileManager.default.removeItem(at: workDir) }
    }

    private func run(_ args: [String]) throws -> (status: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = photonsctlURL
        process.arguments = args
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus,
                String(decoding: outData, as: UTF8.self),
                String(decoding: errData, as: UTF8.self))
    }

    // MARK: - synthetic textured world and source PNGs

    private static func mix(_ value: UInt64) -> UInt64 {
        var z = value &+ 0x9E3779B97F4A7C15
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    private static func hash2(_ ix: Int, _ iy: Int, seed: UInt64) -> Double {
        let ux = UInt64(bitPattern: Int64(ix)) &* 0x9E3779B97F4A7C15
        let uy = UInt64(bitPattern: Int64(iy)) &* 0xC2B2AE3D27D4EB4F
        let h = mix(ux ^ mix(uy ^ seed))
        return Double(h & 0xFFFFFF) / Double(0x1000000)
    }

    private static func valueNoise(_ x: Double, _ y: Double, seed: UInt64) -> Double {
        let ix = Int(floor(x)), iy = Int(floor(y))
        let fx = x - Double(ix), fy = y - Double(iy)
        let ux = fx * fx * (3 - 2 * fx)
        let uy = fy * fy * (3 - 2 * fy)
        let a = hash2(ix, iy, seed: seed)
        let b = hash2(ix + 1, iy, seed: seed)
        let c = hash2(ix, iy + 1, seed: seed)
        let d = hash2(ix + 1, iy + 1, seed: seed)
        return (a * (1 - ux) + b * ux) * (1 - uy) + (c * (1 - ux) + d * ux) * uy
    }

    private static func sampleWorld(direction d: SIMD3<Double>) -> (Double, Double, Double) {
        let lon = atan2(d.x, d.z)
        let r = (d.x * d.x + d.z * d.z).squareRoot()
        let lat = atan2(d.y, r)
        var u = (lon + Double.pi) / (2.0 * Double.pi)
        u = u - floor(u)
        let v = min(0.999, max(0.0, (lat + Double.pi / 2.0) / Double.pi))
        let coarse = valueNoise(u * 32, v * 32, seed: 11) - 0.5
        let medium = valueNoise(u * 96, v * 96, seed: 23) - 0.5
        let fine = valueNoise(u * 256, v * 256, seed: 37) - 0.5
        let block = hash2(Int(floor(u * 256)), Int(floor(v * 160)), seed: 59) - 0.5
        let base = 0.30 + 0.10 * coarse + 0.07 * medium + 0.04 * fine + 0.14 * block
        let red = base + 0.02 * (valueNoise(u * 64, v * 64, seed: 71) - 0.5)
        let blue = base * 0.90 + 0.03 * (valueNoise(u * 48, v * 48, seed: 83) - 0.5)
        func clamp(_ x: Double) -> Double { min(0.95, max(0.02, x)) }
        return (clamp(red), clamp(base), clamp(blue))
    }

    private static func rotMatrix(yaw: Double) -> [Double] {
        let y = yaw * .pi / 180
        let cy = cos(y), sy = sin(y)
        return [cy, 0, sy, 0, 1, 0, -sy, 0, cy]
    }

    private static func mulVec3(_ m: [Double], _ v: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3<Double>(m[0] * v.x + m[1] * v.y + m[2] * v.z,
                      m[3] * v.x + m[4] * v.y + m[5] * v.z,
                      m[6] * v.x + m[7] * v.y + m[8] * v.z)
    }

    private static func linearToSRGB(_ value: Double) -> Double {
        let c = min(1.2, max(0.0, value))
        if c <= 0.0031308 { return 12.92 * c }
        return 1.055 * pow(c, 1.0 / 2.4) - 0.055
    }

    private func writeSourcePNG(to url: URL, width: Int = 480, height: Int = 320,
                                yaw: Double, hfov: Double = 50) throws {
        let R = Self.rotMatrix(yaw: yaw)
        let f = Double(width) / 2.0 / tan(hfov * .pi / 360.0)
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            let py = Double(y) + 0.5
            for x in 0..<width {
                let px = Double(x) + 0.5
                let dx = (px - Double(width) / 2.0) / f
                let dy = (py - Double(height) / 2.0) / f
                let len = (dx * dx + dy * dy + 1.0).squareRoot()
                let ray = SIMD3<Double>(dx / len, dy / len, 1.0 / len)
                let wd = Self.mulVec3(R, ray)
                let (r, g, b) = Self.sampleWorld(direction: wd)
                let i = (y * width + x) * 4
                rgba[i] = UInt8(min(255, max(0, (Self.linearToSRGB(r) * 255.0).rounded())))
                rgba[i + 1] = UInt8(min(255, max(0, (Self.linearToSRGB(g) * 255.0).rounded())))
                rgba[i + 2] = UInt8(min(255, max(0, (Self.linearToSRGB(b) * 255.0).rounded())))
                rgba[i + 3] = 255
            }
        }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let data = Data(rgba)
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false,
                                  intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw NSError(domain: "fixture", code: 1) }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw NSError(domain: "fixture", code: 2) }
    }

    private func writeSourcePair() throws -> (a: URL, b: URL) {
        let a = workDir.appendingPathComponent("a.png")
        let b = workDir.appendingPathComponent("b.png")
        try writeSourcePNG(to: a, yaw: 0)
        try writeSourcePNG(to: b, yaw: 25)
        return (a, b)
    }

    // MARK: - output / metadata helpers

    private func canvasFromStdout(_ stdout: String) throws -> (width: Int, height: Int) {
        let line = try XCTUnwrap(stdout.split(separator: "\n").first { $0.hasPrefix("canvas") },
                                 "stdout: \(stdout)")
        let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard parts.count >= 4, let w = Int(parts[1]), parts[2] == "x", let h = Int(parts[3]) else {
            throw NSError(domain: "stdout", code: 1, userInfo: [NSLocalizedDescriptionKey: "bad canvas line: \(line)"])
        }
        return (w, h)
    }

    private func decodePacket(_ value: String) throws -> Data {
        guard value.hasPrefix("deflate:") else {
            guard let data = Data(base64Encoded: value) else {
                throw NSError(domain: "packet", code: 1)
            }
            return data
        }
        let fields = value.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard fields.count == 3, let size = Int(fields[1]),
              let input = Data(base64Encoded: String(fields[2])), !input.isEmpty else {
            throw NSError(domain: "packet", code: 2)
        }
        var output = Data(count: size + 1)
        let decoded = output.withUnsafeMutableBytes { dst -> Int in
            input.withUnsafeBytes { src -> Int in
                guard let dstBase = dst.bindMemory(to: UInt8.self).baseAddress,
                      let srcBase = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(dstBase, size + 1, srcBase, input.count,
                                                 nil, COMPRESSION_ZLIB)
            }
        }
        guard decoded == size else { throw NSError(domain: "packet", code: 3) }
        output.count = decoded
        return output
    }

    private func mutableMetadata(_ source: CGImageSource) -> CGMutableImageMetadata? {
        guard let raw = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
              let copy = CGImageMetadataCreateMutableCopy(raw) else { return nil }
        _ = CGImageMetadataRegisterNamespaceForPrefix(
            copy, "https://photons.app/ns/panorama/1.0/" as CFString,
            "photonsPano" as CFString, nil)
        return copy
    }

    private func manifestProjection(from url: URL) throws -> String {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let meta = try XCTUnwrap(mutableMetadata(source))
        let value = try XCTUnwrap(
            CGImageMetadataCopyStringValueWithPath(meta, nil, "photonsPano:Manifest" as CFString) as String?,
            "缺少 photonsPano:Manifest")
        let data = try decodePacket(value)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try XCTUnwrap(object["projection"] as? String)
    }

    private func imageTypeLabel(from url: URL) throws -> String? {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        guard let meta = mutableMetadata(source) else { return nil }
        return CGImageMetadataCopyStringValueWithPath(
            meta, nil, "photonsPano:ImageType" as CFString) as String?
    }

    private func userComment(from url: URL) throws -> String? {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any]
        else { return nil }
        return exif[kCGImagePropertyExifUserComment as String] as? String
    }

    private func trimmedComment(_ value: String?) -> String {
        guard var s = value else { return "" }
        while s.hasSuffix("\0") { s.removeLast() }
        return s
    }

    // MARK: - ⑦ success + ⑫ identity label

    func testStitchPerspectiveWritesLinearDNGAndLabel() throws {
        let (a, b) = try writeSourcePair()
        let out = workDir.appendingPathComponent("out.dng")
        let result = try run(["panorama", "stitch", "--projection", "perspective",
                              out.path, a.path, b.path])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        for needle in ["projection  perspective", "canvas", "frames      2", "residual", "dng"] {
            XCTAssertTrue(result.stdout.contains(needle), "stdout 缺少 \(needle):\n\(result.stdout)")
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: out.path)
        XCTAssertGreaterThan((attrs[.size] as? NSNumber)?.intValue ?? 0, 0)
        let canvas = try canvasFromStdout(result.stdout)

        let source = try XCTUnwrap(CGImageSourceCreateWithURL(out as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 1)
        let properties = try XCTUnwrap(
            CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual((properties[kCGImagePropertyPixelWidth as CFString] as? NSNumber)?.intValue,
                       canvas.width)
        XCTAssertEqual((properties[kCGImagePropertyPixelHeight as CFString] as? NSNumber)?.intValue,
                       canvas.height)
        XCTAssertEqual(try manifestProjection(from: out), "perspective")

        // ⑫ explicit identity label survives in XMP and EXIF UserComment; pixels still decode.
        XCTAssertEqual(try imageTypeLabel(from: out), "Panorama")
        let comment = trimmedComment(try userComment(from: out))
        XCTAssertTrue(comment.components(separatedBy: .newlines).contains("Photons Panorama"),
                      "UserComment=\(comment)")
        let filter = try XCTUnwrap(CIRAWFilter(imageURL: out))
        let output = try XCTUnwrap(filter.outputImage)
        XCTAssertEqual(Int(output.extent.width.rounded()), canvas.width)
        XCTAssertEqual(Int(output.extent.height.rounded()), canvas.height)
        print("CLI_STITCH canvas=\(canvas.width)x\(canvas.height) out=\(out.path)")
    }

    // MARK: - ⑧ three projections

    func testAllThreeProjectionsReachable() throws {
        let (a, b) = try writeSourcePair()
        for projection in ["cylindrical", "spherical"] {
            let out = workDir.appendingPathComponent("\(projection).dng")
            let result = try run(["panorama", "stitch", "--projection", projection,
                                  out.path, a.path, b.path])
            XCTAssertEqual(result.status, 0, "\(projection) stderr: \(result.stderr)")
            XCTAssertTrue(FileManager.default.fileExists(atPath: out.path))
            let size = (try FileManager.default.attributesOfItem(atPath: out.path)[.size] as? NSNumber)?.intValue ?? 0
            XCTAssertGreaterThan(size, 0)
            let canvas = try canvasFromStdout(result.stdout)
            XCTAssertGreaterThan(canvas.width, 0, "\(projection) canvas width")
            XCTAssertGreaterThan(canvas.height, 0, "\(projection) canvas height")
            XCTAssertEqual(try manifestProjection(from: out), projection)
            print("CLI_PROJECTION \(projection) canvas=\(canvas.width)x\(canvas.height)")
        }
    }

    // MARK: - ⑨ argument rejection

    func testInvalidArgumentsAreRejected() throws {
        let (a, b) = try writeSourcePair()
        func rejected(_ args: [String], _ label: String) throws -> String {
            let result = try run(args)
            XCTAssertNotEqual(result.status, 0, "\(label) 应拒绝，stdout：\(result.stdout)")
            return result.stderr
        }

        let missingProjection = try rejected(
            ["panorama", "stitch", workDir.appendingPathComponent("r1.dng").path, a.path, b.path],
            "缺 --projection")
        XCTAssertTrue(missingProjection.contains("projection"), "stderr: \(missingProjection)")

        _ = try rejected(["panorama", "stitch", "--projection", "fisheye",
                          workDir.appendingPathComponent("r2.dng").path, a.path, b.path],
                         "非法 projection")

        _ = try rejected(["panorama", "stitch", "--projection", "perspective",
                          workDir.appendingPathComponent("r3.dng").path, a.path],
                         "只有 1 个输入")

        _ = try rejected(["panorama", "stitch", "--projection", "perspective",
                          workDir.appendingPathComponent("r4.png").path, a.path, b.path],
                         "输出不是 .dng")

        // out == input: use a .dng-named input copy so the same-path guard (not extension) rejects.
        let same = workDir.appendingPathComponent("same.dng")
        try FileManager.default.copyItem(at: a, to: same)
        let before = try Data(contentsOf: same)
        let shaBefore = SHA256.hash(data: before).map { String(format: "%02x", $0) }.joined()
        _ = try rejected(["panorama", "stitch", "--projection", "perspective",
                          same.path, same.path, b.path],
                         "输出与输入同路径")
        let after = try Data(contentsOf: same)
        let shaAfter = SHA256.hash(data: after).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(shaBefore, shaAfter, "同路径拒绝不得改动输入")

        _ = try rejected(["panorama", "stitch", "--projection", "perspective", "--scale", "0",
                          workDir.appendingPathComponent("r5.dng").path, a.path, b.path],
                         "--scale 0")
    }

    // MARK: - ⑩ library import (default copy) + develop

    func testStitchImportsIntoLibraryAndDevelops() throws {
        let (a, b) = try writeSourcePair()
        let pkg = workDir.appendingPathComponent("t.photonslibrary")
        _ = try Catalog.create(at: pkg)
        let out = workDir.appendingPathComponent("out2.dng")
        let result = try run(["panorama", "stitch", "--projection", "perspective",
                              "--library", pkg.path, out.path, a.path, b.path])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        XCTAssertTrue(result.stdout.contains("import"), "stdout:\n\(result.stdout)")
        let canvas = try canvasFromStdout(result.stdout)
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.path), "入库默认 copy 应保留原 DNG")

        let assetsResult = try run(["library", "assets", pkg.path, "--json"])
        XCTAssertEqual(assetsResult.status, 0, "stderr: \(assetsResult.stderr)")
        let rows = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(assetsResult.stdout.utf8)) as? [[String: Any]],
            "stdout: \(assetsResult.stdout)")
        XCTAssertEqual(rows.count, 1, "stdout: \(assetsResult.stdout)")
        let asset = rows[0]
        XCTAssertEqual(asset["ext"] as? String, "dng")
        XCTAssertEqual(asset["width"] as? Int, canvas.width)
        XCTAssertEqual(asset["height"] as? Int, canvas.height)
        let assetID = try XCTUnwrap(asset["id"] as? String)

        let edit = EditModel(light: LightGroup(exposure: 1))
        let editData = try JSONEncoder().encode(edit)
        let editURL = workDir.appendingPathComponent("edit.json")
        try editData.write(to: editURL)
        let developResult = try run(["library", "develop", "set", pkg.path,
                                     "--asset", assetID, "--edit", editURL.path])
        XCTAssertEqual(developResult.status, 0, "stderr: \(developResult.stderr)")
        print("CLI_IMPORT asset=\(assetID) ext=dng size=\(canvas.width)x\(canvas.height)")
    }
}
