import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 744 — `library asset <pkg> <id>` 文本输出补齐剩余 JSON 字段
/// （cameraMake/Model/lens/captureTimeSource/quickHash/developVersion/historyEnd/
/// editTime/stackId/stackRank/renderVersion/importedAt/checkedAt）。
final class AssetTextComplete744Tests: XCTestCase {

    private var workDir: URL!
    private var pkgURL: URL!
    private var catalog: Catalog!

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
            .appendingPathComponent("photons-asset-text-744-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("assettext.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkgURL)

        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            try db.execute(sql: """
                INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                   content_hash, quick_hash, width, height, capture_time, capture_local_date,
                                   capture_time_source, camera_make, camera_model, camera_key, lens,
                                   rating, flag, color_label, develop_json, develop_version, history_end,
                                   edit_time, render_version, imported_at, checked_at, deleted)
                VALUES('t1', 'r1', 't1.jpg', 't1.jpg', 'jpg', 'jpeg', 12345, 1700000000,
                       'hash-t1', 'qh-t1', 4000, 3000, '2026-01-02T03:04:05Z', '2026-01-02',
                       'exif', 'Leica', 'SL3', 'leica-sl3', 'APO-SUMMICRON-SL 1:2/35 ASPH.',
                       4, 'pick', 'red', '{}', 3, 2,
                       '2026-12-18T10:00:00Z', 4, '2026-09-01T00:00:00Z', '2026-12-18T00:00:00Z', 0)
                """)
        }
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

    func testTextHasAllJsonFields() throws {
        let result = try run(["library", "asset", pkgURL.path, "t1"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let lines = Set(result.stdout.components(separatedBy: "\n"))

        let expected = [
            "cameraMake  Leica",
            "cameraModel  SL3",
            "lens  APO-SUMMICRON-SL 1:2/35 ASPH.",
            "captureTimeSource  exif",
            "quickHash  qh-t1",
            "developVersion  3",
            "historyEnd  2",
            "editTime  2026-12-18T10:00:00Z",
            "stackId  ",
            "stackRank  0",
            "renderVersion  4",
            "importedAt  2026-09-01T00:00:00Z",
            "checkedAt  2026-12-18T00:00:00Z",
        ]
        for line in expected {
            XCTAssertTrue(lines.contains(line), "missing line '\(line)' in stdout: \(result.stdout)")
        }
        // 既有 736 行仍在
        XCTAssertTrue(lines.contains("keywords  "), "stdout: \(result.stdout)")
        XCTAssertTrue(lines.contains("albumIds  "), "stdout: \(result.stdout)")
        XCTAssertTrue(lines.contains("missing  false"), "stdout: \(result.stdout)")
        XCTAssertTrue(lines.contains("deleted  false"), "stdout: \(result.stdout)")
    }
}
