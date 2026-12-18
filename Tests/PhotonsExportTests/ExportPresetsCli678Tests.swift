import XCTest
import Foundation
import PhotonsExport

final class ExportPresetsCli678Tests: XCTestCase {

    private var workDir: URL!
    private var presetsDir: URL!
    private var emptyDir: URL!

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
            .appendingPathComponent("photons-export-presets-678-\(UUID().uuidString)", isDirectory: true)
        presetsDir = workDir.appendingPathComponent("presets", isDirectory: true)
        emptyDir = workDir.appendingPathComponent("empty", isDirectory: true)
        try FileManager.default.createDirectory(at: presetsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)

        let alpha = try ExportPreset(name: "Alpha Web", format: .jpeg, longEdge: 2048, quality: 0.8)
        try alpha.data().write(to: presetsDir.appendingPathComponent("Alpha.json"))
        try Data("{not json".utf8).write(to: presetsDir.appendingPathComponent("Broken.json"))
        let noName = try ExportPreset(format: .png)
        try noName.data().write(to: presetsDir.appendingPathComponent("NoName.json"))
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

    func testJsonListsPresetsReadabilityNameFormat() throws {
        let result = try run(["export", "presets", "--dir", presetsDir.path, "--json"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let rows = try jsonObjects(result.stdout)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.map { $0["file"] as? String }, ["Alpha.json", "Broken.json", "NoName.json"])

        let alpha = rows[0]
        XCTAssertEqual(alpha["readable"] as? Bool, true)
        XCTAssertEqual(alpha["name"] as? String, "Alpha Web")
        XCTAssertEqual(alpha["format"] as? String, "jpeg")
        XCTAssertEqual(alpha["id"] as? String, "Alpha")
        XCTAssertNil(alpha["error"])

        let broken = rows[1]
        XCTAssertEqual(broken["readable"] as? Bool, false)
        let error = broken["error"] as? String
        XCTAssertNotNil(error)
        XCTAssertFalse((error ?? "").isEmpty)
        XCTAssertEqual(broken["format"] as? String, "")

        let noName = rows[2]
        XCTAssertEqual(noName["readable"] as? Bool, true)
        XCTAssertEqual(noName["name"] as? String, "")
        XCTAssertEqual(noName["format"] as? String, "png")
    }

    func testTextModeAndEmptyDirectory() throws {
        let text = try run(["export", "presets", "--dir", presetsDir.path])
        XCTAssertEqual(text.status, 0, "stderr: \(text.stderr)")
        XCTAssertTrue(text.stdout.contains("Alpha.json\tAlpha Web\tjpeg"), "stdout: \(text.stdout)")
        XCTAssertTrue(text.stdout.contains("Broken.json\tUNREADABLE"), "stdout: \(text.stdout)")

        let emptyJson = try run(["export", "presets", "--dir", emptyDir.path, "--json"])
        XCTAssertEqual(emptyJson.status, 0, "stderr: \(emptyJson.stderr)")
        XCTAssertEqual(emptyJson.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "[]")

        let emptyText = try run(["export", "presets", "--dir", emptyDir.path])
        XCTAssertEqual(emptyText.status, 0, "stderr: \(emptyText.stderr)")
        XCTAssertEqual(emptyText.stdout, "")
    }

    func testMissingDirectoryFails() throws {
        let result = try run(["export", "presets", "--dir", "/nonexistent/presets-xyz"])
        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue((result.stdout + result.stderr).contains("no such presets directory"),
                      "stdout: \(result.stdout) stderr: \(result.stderr)")
    }
}
