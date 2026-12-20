import XCTest
import Foundation
import CoreGraphics
import ImageIO
import Compression
import CryptoKit

/// 796 — `photonsctl hdr merge` end to end: linear DNG output, manifest, deghost/align flags and
/// argument rejection. Mirrors `PanoramaCliTests` (Process + `.build/debug/photonsctl`).
final class HDRCliTests: XCTestCase {

    private var workDir: URL!
    private var fixtureA: URL!
    private var fixtureB: URL!

    private var photonsctlURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()        // Tests/PhotonsCatalogTests
            .deletingLastPathComponent()        // Tests
            .deletingLastPathComponent()        // worktree
            .appendingPathComponent(".build/debug/photonsctl")
    }

    private var fixturesRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Tests/Fixtures")
    }

    override func setUpWithError() throws {
        let bin = photonsctlURL
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: bin.path),
                      "expected built binary at \(bin.path)")
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-hdr-cli-796-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let fixtures = workDir.appendingPathComponent("fixtures", isDirectory: true)
        try FileManager.default.createDirectory(at: fixtures, withIntermediateDirectories: true)
        fixtureA = fixtures.appendingPathComponent("hdr-bracket-a.dng")
        fixtureB = fixtures.appendingPathComponent("hdr-bracket-b.dng")
        try FileManager.default.copyItem(at: fixturesRoot.appendingPathComponent("hdr-bracket-a.dng"),
                                         to: fixtureA)
        try FileManager.default.copyItem(at: fixturesRoot.appendingPathComponent("hdr-bracket-b.dng"),
                                         to: fixtureB)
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

    // MARK: - manifest helpers (independent of PhotonsHDRMerge)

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

    private func manifestJSON(_ url: URL) throws -> [String: Any] {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let raw = try XCTUnwrap(CGImageSourceCopyMetadataAtIndex(source, 0, nil))
        let meta = try XCTUnwrap(CGImageMetadataCreateMutableCopy(raw))
        _ = CGImageMetadataRegisterNamespaceForPrefix(
            meta, "https://photons.app/ns/hdrmerge/1.0/" as CFString, "photonsHDR" as CFString, nil)
        let value = try XCTUnwrap(
            CGImageMetadataCopyStringValueWithPath(meta, nil, "photonsHDR:Manifest" as CFString) as String?,
            "缺少 photonsHDR:Manifest")
        let data = try decodePacket(value)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: - W12 success path

    func testW12CLISuccess() throws {
        let out = workDir.appendingPathComponent("out.dng")
        let started = Date()
        let result = try run(["hdr", "merge", out.path, fixtureA.path, fixtureB.path])
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        for needle in ["output      ", "canvas      2094 x 1774", "frames      2",
                       "reference   hdr-bracket-b.dng", "metadata    hdr-bracket-a.dng",
                       "deghost     none", "align       on", "ev          ", "dng         ",
                       "output      \(out.path)", "dng         \(out.path)"] {
            XCTAssertTrue(result.stdout.contains(needle),
                          "stdout 缺少 \(needle):\n\(result.stdout)")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.path))
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(out as CFURL, nil))
        let properties = try XCTUnwrap(
            CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let tiff = (properties[kCGImagePropertyTIFFDictionary as CFString] as? [String: Any]) ?? [:]
        let photometric = (properties["PhotometricInterpretation" as CFString] as? NSNumber)?.intValue
            ?? (tiff["PhotometricInterpretation"] as? NSNumber)?.intValue
        XCTAssertEqual(photometric, 34892, "properties=\(properties)")
        let manifest = try manifestJSON(out)
        let sources = try XCTUnwrap(manifest["sources"] as? [String])
        XCTAssertEqual(sources, ["hdr-bracket-a.dng", "hdr-bracket-b.dng"])
        print(String(format: "CLI_HDR elapsed=%.2fs output=%@", elapsed, out.path))
    }

    // MARK: - W13 deghost / no-align

    func testW13CLIDeghostHigh() throws {
        let out = workDir.appendingPathComponent("out-high.dng")
        let result = try run(["hdr", "merge", "--deghost", "high", out.path,
                              fixtureA.path, fixtureB.path])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        XCTAssertTrue(result.stdout.contains("deghost     high"), "stdout:\n\(result.stdout)")
        let manifest = try manifestJSON(out)
        XCTAssertEqual(manifest["deghost"] as? String, "high")
    }

    func testW13CLINoAlign() throws {
        let out = workDir.appendingPathComponent("out-noalign.dng")
        let result = try run(["hdr", "merge", "--no-align", out.path,
                              fixtureA.path, fixtureB.path])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        XCTAssertTrue(result.stdout.contains("align       off"), "stdout:\n\(result.stdout)")
        let manifest = try manifestJSON(out)
        XCTAssertEqual(manifest["align"] as? Bool, false)
        let alignments = try XCTUnwrap(manifest["alignments"] as? [[String: Any]])
        XCTAssertEqual(alignments.count, 2)
        for alignment in alignments {
            XCTAssertEqual(alignment["model"] as? String, "identity")
            XCTAssertEqual((alignment["inliers"] as? NSNumber)?.intValue, 0)
        }
    }

    // MARK: - W14 rejection paths

    func testW14CLIRejections() throws {
        let out = workDir.appendingPathComponent("rejected.dng")
        func rejected(_ args: [String], _ label: String) throws {
            let result = try run(args)
            XCTAssertNotEqual(result.status, 0, "\(label) 应拒绝，stdout：\(result.stdout)")
        }

        try rejected(["hdr"], "hdr 后无参数")
        try rejected(["hdr", "stitch", out.path, fixtureA.path, fixtureB.path], "缺 merge 子命令")
        try rejected(["hdr", "merge", workDir.appendingPathComponent("out.jpg").path,
                      fixtureA.path, fixtureB.path], "输出不是 .dng")
        try rejected(["hdr", "merge", out.path, fixtureA.path], "只有 1 个输入")
        try rejected(["hdr", "merge", out.path,
                      workDir.appendingPathComponent("missing.dng").path, fixtureB.path],
                     "输入不存在")
        try rejected(["hdr", "merge", "--deghost", "bogus", out.path,
                      fixtureA.path, fixtureB.path], "非法 --deghost")

        let same = workDir.appendingPathComponent("same.dng")
        try FileManager.default.copyItem(at: fixtureA, to: same)
        let before = try Data(contentsOf: same)
        let shaBefore = SHA256.hash(data: before).map { String(format: "%02x", $0) }.joined()
        try rejected(["hdr", "merge", same.path, same.path, fixtureB.path], "输出与输入同路径")
        let after = try Data(contentsOf: same)
        let shaAfter = SHA256.hash(data: after).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(shaBefore, shaAfter, "同路径拒绝不得改动输入")
    }
}
