import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 706 — `library asset --json` 与 `library assets --json` 携带
/// `cameraMake` / `cameraModel` / `lens` / `captureTimeSource`。
///
/// 夹具：2 张活资产 `c1` / `c2`。`c1` 四个字段均有值；`c2` 四列均 NULL（输出应为 `""`）。
final class AssetCameraFields706Tests: XCTestCase {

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
            .appendingPathComponent("photons-camera-706-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("camera.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkgURL)

        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            try db.execute(sql: """
                INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                   content_hash, width, height, capture_time, capture_local_date,
                                   capture_time_source, camera_make, camera_model, camera_key, lens,
                                   rating, flag, color_label, develop_json, develop_version,
                                   render_version, imported_at, deleted, missing)
                VALUES('c1', 'r1', 'c1.jpg', 'c1.jpg', 'jpg', 'jpeg', 12345, 1700000000,
                       'hash-c1', 4000, 3000, '2026-01-02T03:04:05Z', '2026-01-02',
                       'exif', 'Leica', 'SL3', 'leica-sl3', 'APO-SUMMICRON-SL 1:2/35 ASPH.',
                       4, 'pick', 'red', '{}', 1, 1, '2026-01-01T00:00:00Z', 0, 0)
                """)
            try db.execute(sql: """
                INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                   content_hash, width, height, capture_time, capture_local_date,
                                   capture_time_source, camera_make, camera_model, camera_key, lens,
                                   rating, flag, color_label, develop_json, develop_version,
                                   render_version, imported_at, deleted, missing)
                VALUES('c2', 'r1', 'c2.jpg', 'c2.jpg', 'jpg', 'jpeg', 12345, 1700000000,
                       'hash-c2', 4000, 3000, NULL, NULL,
                       NULL, NULL, NULL, NULL, NULL,
                       3, 'reject', 'blue', '{}', 1, 1, '2026-01-01T00:00:00Z', 0, 0)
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

    private func assetJSON(_ id: String) throws -> [String: Any] {
        let result = try run(["library", "asset", pkgURL.path, id, "--json"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        return try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any],
            "stdout: \(result.stdout)")
    }

    private func assertCameraFields(_ obj: [String: Any],
                                    make: String, model: String, lens: String, source: String,
                                    file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(obj["cameraMake"] as? String, make, file: file, line: line)
        XCTAssertEqual(obj["cameraModel"] as? String, model, file: file, line: line)
        XCTAssertEqual(obj["lens"] as? String, lens, file: file, line: line)
        XCTAssertEqual(obj["captureTimeSource"] as? String, source, file: file, line: line)
    }

    func testAssetJsonCarriesCameraFields() throws {
        let c1 = try assetJSON("c1")
        assertCameraFields(c1,
                           make: "Leica",
                           model: "SL3",
                           lens: "APO-SUMMICRON-SL 1:2/35 ASPH.",
                           source: "exif")
        XCTAssertEqual(c1["cameraKey"] as? String, "leica-sl3")
        XCTAssertEqual(c1["id"] as? String, "c1")

        let c2 = try assetJSON("c2")
        assertCameraFields(c2, make: "", model: "", lens: "", source: "")
        XCTAssertNotNil(c2["cameraKey"] as? String)
        XCTAssertEqual(c2["cameraKey"] as? String, "")
    }

    func testAssetsJsonCarriesCameraFields() throws {
        let result = try run(["library", "assets", pkgURL.path, "--json"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let rows = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [[String: Any]],
            "stdout: \(result.stdout)")
        XCTAssertEqual(rows.count, 2, "stdout: \(result.stdout)")

        var byId: [String: [String: Any]] = [:]
        for row in rows {
            if let id = row["id"] as? String { byId[id] = row }
        }
        XCTAssertEqual(Set(byId.keys), ["c1", "c2"])

        let c1 = try XCTUnwrap(byId["c1"])
        assertCameraFields(c1,
                           make: "Leica",
                           model: "SL3",
                           lens: "APO-SUMMICRON-SL 1:2/35 ASPH.",
                           source: "exif")
        XCTAssertEqual(c1["cameraKey"] as? String, "leica-sl3")

        let c2 = try XCTUnwrap(byId["c2"])
        assertCameraFields(c2, make: "", model: "", lens: "", source: "")
        XCTAssertNotNil(c2["cameraKey"] as? String)
        XCTAssertEqual(c2["cameraKey"] as? String, "")
    }
}
