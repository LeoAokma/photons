import XCTest
import Foundation
import PhotonsExport

/// 697 — `photonsctl export presets --json` readable rows carry `ExportPreset.reportFields`
/// alongside the existing file/id/readable/name/format keys; unreadable rows and text mode unchanged.
final class ExportPresetsFields697Tests: XCTestCase {

    private var workDir: URL!
    private var presetsDir: URL!

    private var photonsctlURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()        // Tests/PhotonsExportTests
            .deletingLastPathComponent()        // Tests
            .deletingLastPathComponent()        // worktree
            .appendingPathComponent(".build/debug/photonsctl")
    }

    override func setUpWithError() throws {
        let bin = photonsctlURL
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: bin.path),
                      "expected built binary at \(bin.path)")

        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-export-presets-fields-697-\(UUID().uuidString)", isDirectory: true)
        presetsDir = workDir.appendingPathComponent("presets", isDirectory: true)
        try FileManager.default.createDirectory(at: presetsDir, withIntermediateDirectories: true)

        var alpha = ExportPreset(name: "Alpha Web", format: .jpeg, longEdge: 2048, quality: 0.8)
        alpha.resampling = .lanczos3
        alpha.outputSharpening = OutputSharpening(amount: 80, radius: 1.5, masking: 25)
        try alpha.data().write(to: presetsDir.appendingPathComponent("Alpha.json"))
        try Data("{not json".utf8).write(to: presetsDir.appendingPathComponent("Broken.json"))
        let plain = try ExportPreset(format: .jpeg)
        try plain.data().write(to: presetsDir.appendingPathComponent("Plain.json"))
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

    private func jsonObjects(_ stdout: String) throws -> [[String: Any]] {
        try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(stdout.utf8)) as? [[String: Any]],
            "stdout: \(stdout)")
    }

    func testReadableRowsCarryReportFields() throws {
        let result = try run(["export", "presets", "--dir", presetsDir.path, "--json"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let rows = try jsonObjects(result.stdout)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.map { $0["file"] as? String }, ["Alpha.json", "Broken.json", "Plain.json"])

        let alpha = rows[0]
        XCTAssertEqual(alpha["file"] as? String, "Alpha.json")
        XCTAssertEqual(alpha["id"] as? String, "Alpha")
        XCTAssertEqual(alpha["readable"] as? Bool, true)
        XCTAssertEqual(alpha["name"] as? String, "Alpha Web")
        XCTAssertEqual(alpha["format"] as? String, "jpeg")
        XCTAssertNil(alpha["error"])

        XCTAssertEqual(alpha["resampling"] as? String, "lanczos3")
        XCTAssertEqual(alpha["sharpenAmount"] as? Double, 80)
        XCTAssertEqual(alpha["sharpenRadius"] as? Double, 1.5)
        XCTAssertEqual(alpha["sharpenMasking"] as? Double, 25)
        XCTAssertNotNil(alpha["longEdge"])
        XCTAssertNotNil(alpha["quality"])
        XCTAssertNotNil(alpha["hdr"])
        XCTAssertNotNil(alpha["writeXMP"])
        XCTAssertNotNil(alpha["nameTemplate"])
        XCTAssertNotNil(alpha["bitDepth"])
        XCTAssertNotNil(alpha["colorSpace"])

        let broken = rows[1]
        XCTAssertEqual(broken["file"] as? String, "Broken.json")
        XCTAssertEqual(broken["id"] as? String, "Broken")
        XCTAssertEqual(broken["readable"] as? Bool, false)
        let error = broken["error"] as? String
        XCTAssertNotNil(error)
        XCTAssertFalse((error ?? "").isEmpty)
        XCTAssertNil(broken["resampling"])
        XCTAssertNil(broken["summary"])
        XCTAssertNil(broken["sharpenAmount"])

        let plain = rows[2]
        XCTAssertEqual(plain["file"] as? String, "Plain.json")
        XCTAssertEqual(plain["id"] as? String, "Plain")
        XCTAssertEqual(plain["readable"] as? Bool, true)
        XCTAssertEqual(plain["name"] as? String, "")
        XCTAssertEqual(plain["format"] as? String, "jpeg")
        XCTAssertNil(plain["error"])
        XCTAssertEqual(plain["resampling"] as? String, "area")
        XCTAssertEqual(plain["sharpenAmount"] as? Double, 0)
    }

    func testTextModeUnchanged() throws {
        let text = try run(["export", "presets", "--dir", presetsDir.path])
        XCTAssertEqual(text.status, 0, "stderr: \(text.stderr)")
        XCTAssertTrue(text.stdout.contains("Alpha.json\tAlpha Web\tjpeg"), "stdout: \(text.stdout)")
        XCTAssertTrue(text.stdout.contains("Broken.json\tUNREADABLE"), "stdout: \(text.stdout)")
        XCTAssertTrue(text.stdout.contains("Plain.json\t-\tjpeg"), "stdout: \(text.stdout)")

        let lines = text.stdout.split(separator: "\n", omittingEmptySubsequences: false)
            .dropLast() // trailing newline
        XCTAssertEqual(lines.count, 3, "stdout: \(text.stdout)")
        for line in lines {
            XCTAssertEqual(line.split(separator: "\t").count, 3, "line: \(line)")
        }
    }
}
