import XCTest
import Foundation
import PhotonsExport
import PhotonsLocalization

/// 729 — `photonsctl export presets --json` readable rows carry `ExportPreset.summary`
/// alongside the existing file/id/readable/name/format and reportFields keys;
/// unreadable rows and text mode unchanged.
final class ExportPresetsSummaryJson729Tests: XCTestCase {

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
            .appendingPathComponent("photons-export-presets-summary-729-\(UUID().uuidString)", isDirectory: true)
        presetsDir = workDir.appendingPathComponent("presets", isDirectory: true)
        try FileManager.default.createDirectory(at: presetsDir, withIntermediateDirectories: true)

        var custom = ExportPreset(name: "Custom", format: .jpeg, longEdge: 2048, quality: 0.8)
        custom.resampling = .lanczos3
        custom.outputSharpening = OutputSharpening(amount: 80, radius: 1.0, masking: 0)
        try custom.data().write(to: presetsDir.appendingPathComponent("Custom.json"))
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

    func testReadableRowsCarrySummary() throws {
        let result = try run(["export", "presets", "--dir", presetsDir.path, "--json"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let rows = try jsonObjects(result.stdout)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.map { $0["file"] as? String }, ["Broken.json", "Custom.json", "Plain.json"])

        let broken = rows[0]
        XCTAssertEqual(broken["id"] as? String, "Broken")
        XCTAssertEqual(broken["readable"] as? Bool, false)
        let error = broken["error"] as? String
        XCTAssertNotNil(error)
        XCTAssertFalse((error ?? "").isEmpty)
        XCTAssertNil(broken["summary"])

        let customRow = rows[1]
        XCTAssertEqual(customRow["file"] as? String, "Custom.json")
        XCTAssertEqual(customRow["id"] as? String, "Custom")
        XCTAssertEqual(customRow["readable"] as? Bool, true)
        XCTAssertEqual(customRow["name"] as? String, "Custom")
        XCTAssertEqual(customRow["format"] as? String, "jpeg")
        XCTAssertNil(customRow["error"])

        let customURL = presetsDir.appendingPathComponent("Custom.json")
        let customSummary = try ExportPreset.load(from: customURL).summary
        let customSummaryValue = try XCTUnwrap(customRow["summary"] as? String)
        XCTAssertEqual(customSummaryValue, customSummary)
        XCTAssertTrue(customSummaryValue.contains(ExportResampling.lanczos3.displayName),
                      "summary: \(customSummaryValue)")
        XCTAssertTrue(customSummaryValue.contains(Loc.t("锐化 {0}%", String(describing: 80))),
                      "summary: \(customSummaryValue)")

        // Existing reportFields keys remain alongside the new summary.
        XCTAssertEqual(customRow["resampling"] as? String, "lanczos3")
        XCTAssertEqual(customRow["sharpenAmount"] as? Double, 80)
        XCTAssertEqual(customRow["sharpenRadius"] as? Double, 1.0)
        XCTAssertEqual(customRow["sharpenMasking"] as? Double, 0)
        XCTAssertNotNil(customRow["longEdge"])
        XCTAssertNotNil(customRow["quality"])
        XCTAssertNotNil(customRow["hdr"])
        XCTAssertNotNil(customRow["writeXMP"])
        XCTAssertNotNil(customRow["nameTemplate"])
        XCTAssertNotNil(customRow["bitDepth"])
        XCTAssertNotNil(customRow["colorSpace"])

        let plainRow = rows[2]
        XCTAssertEqual(plainRow["file"] as? String, "Plain.json")
        XCTAssertEqual(plainRow["id"] as? String, "Plain")
        XCTAssertEqual(plainRow["readable"] as? Bool, true)
        XCTAssertEqual(plainRow["name"] as? String, "")
        XCTAssertEqual(plainRow["format"] as? String, "jpeg")
        XCTAssertNil(plainRow["error"])

        let plainURL = presetsDir.appendingPathComponent("Plain.json")
        let plainSummary = try ExportPreset.load(from: plainURL).summary
        let plainSummaryValue = try XCTUnwrap(plainRow["summary"] as? String)
        XCTAssertEqual(plainSummaryValue, plainSummary)
        XCTAssertEqual(plainRow["resampling"] as? String, "area")
        XCTAssertEqual(plainRow["sharpenAmount"] as? Double, 0)
    }

    func testTextModeUnchanged() throws {
        let text = try run(["export", "presets", "--dir", presetsDir.path])
        XCTAssertEqual(text.status, 0, "stderr: \(text.stderr)")
        XCTAssertTrue(text.stdout.contains("Custom.json\tCustom\tjpeg"), "stdout: \(text.stdout)")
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
