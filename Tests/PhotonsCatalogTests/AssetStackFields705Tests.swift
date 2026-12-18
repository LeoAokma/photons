import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 705 — `library asset --json` 与 `library assets --json` 携带 `stackId` / `stackRank`。
///
/// 夹具：3 张活资产 `k1` / `k2` / `k3`；进程内 `makeStack(assetIDs: ["k1", "k2"])`，
/// `k3` 不入堆叠。`k1` 为置顶（rank 0），`k2` 为 rank 1，`k3` 无堆叠（stackId == ""、rank 0）。
final class AssetStackFields705Tests: XCTestCase {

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
            .appendingPathComponent("photons-stack-705-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("stack.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkgURL)

        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            for id in ["k1", "k2", "k3"] {
                try db.execute(sql: """
                    INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                       content_hash, width, height, rating, flag, color_label,
                                       develop_json, develop_version, render_version, imported_at,
                                       missing, deleted)
                    VALUES(?, 'r1', ?, ?, 'jpg', 'jpeg', 12345, 1700000000,
                           ?, 4000, 3000, 3, 'pick', 'red',
                           '{}', 1, 1, '2026-01-01T00:00:00Z', 0, 0)
                    """, arguments: [id, "\(id).jpg", "\(id).jpg", "hash-\(id)"])
            }
        }

        let summary = try catalog.makeStack(assetIDs: ["k1", "k2"])
        XCTAssertNotNil(summary, "k1/k2 should form a stack")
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

    private func assertOldAssetKeysPresent(_ obj: [String: Any],
                                            file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNotNil(obj["id"] as? String, file: file, line: line)
        XCTAssertNotNil(obj["relPath"] as? String, file: file, line: line)
        XCTAssertNotNil(obj["filename"] as? String, file: file, line: line)
        XCTAssertNotNil(obj["ext"] as? String, file: file, line: line)
        XCTAssertNotNil(obj["kind"] as? String, file: file, line: line)
        XCTAssertNotNil(obj["rating"] as? Int, file: file, line: line)
        XCTAssertNotNil(obj["flag"] as? String, file: file, line: line)
        XCTAssertNotNil(obj["colorLabel"] as? String, file: file, line: line)
        XCTAssertNotNil(obj["cameraKey"] as? String, file: file, line: line)
        XCTAssertNotNil(obj["captureTime"] as? String, file: file, line: line)
        XCTAssertNotNil(obj["captureLocalDate"] as? String, file: file, line: line)
        XCTAssertNotNil(obj["width"] as? Int, file: file, line: line)
        XCTAssertNotNil(obj["height"] as? Int, file: file, line: line)
        XCTAssertNotNil(obj["contentHash"] as? String, file: file, line: line)
        XCTAssertNotNil(obj["size"] as? Int, file: file, line: line)
        XCTAssertNotNil(obj["mtime"] as? NSNumber, file: file, line: line)
        XCTAssertNotNil(obj["missing"] as? Bool, file: file, line: line)
        XCTAssertNotNil(obj["deleted"] as? Bool, file: file, line: line)
        XCTAssertNotNil(obj["keywords"] as? [String], file: file, line: line)
        XCTAssertNotNil(obj["albumIds"] as? [String], file: file, line: line)
    }

    private func assertOldAssetsRowKeysPresent(_ row: [String: Any],
                                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNotNil(row["id"] as? String, file: file, line: line)
        XCTAssertNotNil(row["relPath"] as? String, file: file, line: line)
        XCTAssertNotNil(row["rating"] as? Int, file: file, line: line)
        XCTAssertNotNil(row["cameraKey"] as? String, file: file, line: line)
        XCTAssertNotNil(row["capture"] as? String, file: file, line: line)
        XCTAssertNotNil(row["localDate"] as? String, file: file, line: line)
        XCTAssertNotNil(row["kind"] as? String, file: file, line: line)
        XCTAssertNotNil(row["filename"] as? String, file: file, line: line)
        XCTAssertNotNil(row["ext"] as? String, file: file, line: line)
        XCTAssertNotNil(row["flag"] as? String, file: file, line: line)
        XCTAssertNotNil(row["colorLabel"] as? String, file: file, line: line)
        XCTAssertNotNil(row["width"] as? Int, file: file, line: line)
        XCTAssertNotNil(row["height"] as? Int, file: file, line: line)
        XCTAssertNotNil(row["missing"] as? Bool, file: file, line: line)
        XCTAssertNotNil(row["deleted"] as? Bool, file: file, line: line)
        XCTAssertNotNil(row["keywords"] as? [String], file: file, line: line)
        XCTAssertNotNil(row["albumIds"] as? [String], file: file, line: line)
    }

    func testAssetJsonCarriesStackFields() throws {
        let k1 = try assetJSON("k1")
        let k2 = try assetJSON("k2")
        let k3 = try assetJSON("k3")

        let k1StackId = try XCTUnwrap(k1["stackId"] as? String)
        let k2StackId = try XCTUnwrap(k2["stackId"] as? String)
        XCTAssertFalse(k1StackId.isEmpty)
        XCTAssertEqual(k1StackId, k2StackId)

        let k1Rank = try XCTUnwrap(k1["stackRank"] as? Int)
        let k2Rank = try XCTUnwrap(k2["stackRank"] as? Int)
        XCTAssertEqual(Set([k1Rank, k2Rank]), [0, 1])
        // `makeStack` 的第一张为置顶（rank 0），另一张为 rank 1。
        XCTAssertEqual(k1Rank, 0)
        XCTAssertEqual(k2Rank, 1)

        XCTAssertEqual(k3["stackId"] as? String, "")
        XCTAssertEqual(k3["stackRank"] as? Int, 0)

        assertOldAssetKeysPresent(k1)
        assertOldAssetKeysPresent(k2)
        assertOldAssetKeysPresent(k3)
    }

    func testAssetsJsonCarriesStackFields() throws {
        let result = try run(["library", "assets", pkgURL.path, "--json"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let rows = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [[String: Any]],
            "stdout: \(result.stdout)")
        // §378：`library assets` 沿用既有投影（每个堆叠只列置顶），所以 3 张里 k1 与 k3 各一行，
        // 非置顶成员 k2 不在列表里（不改变过滤语义；k2 的堆叠字段由 `library asset k2 --json` 覆盖）。
        XCTAssertEqual(rows.count, 2, "stdout: \(result.stdout)")

        var byId: [String: [String: Any]] = [:]
        for row in rows {
            if let id = row["id"] as? String { byId[id] = row }
        }
        XCTAssertEqual(Set(byId.keys), ["k1", "k3"])

        let k1 = try XCTUnwrap(byId["k1"])
        let k3 = try XCTUnwrap(byId["k3"])

        let k1StackId = try XCTUnwrap(k1["stackId"] as? String)
        XCTAssertFalse(k1StackId.isEmpty)
        XCTAssertEqual(k1["stackRank"] as? Int, 0)

        // 顶行与 `library asset k2` 报告同一堆叠、rank 1（非置顶成员被既有投影隐藏）。
        let k2 = try assetJSON("k2")
        XCTAssertEqual(k2["stackId"] as? String, k1StackId)
        XCTAssertEqual(k2["stackRank"] as? Int, 1)

        XCTAssertEqual(k3["stackId"] as? String, "")
        XCTAssertEqual(k3["stackRank"] as? Int, 0)

        assertOldAssetsRowKeysPresent(k1)
        assertOldAssetsRowKeysPresent(k3)
    }
}
