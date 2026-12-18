import XCTest
import Foundation
import GRDB
@testable import PhotonsCatalog

/// 717 — `KeywordCount.id` 稳定标识 + `library keywords --json` 携带 `id`。
final class KeywordCountId717Tests: XCTestCase {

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
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-keyword-count-id-717-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        pkgURL = workDir.appendingPathComponent("kwid.\(LibraryLayout.packageExtension)")
        catalog = try Catalog.create(at: pkgURL)
        try catalog.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO source_roots(id, display_name, path_hint, management_mode, status, created_at)
                VALUES('r1', 'src', ?, 'reference', 'online', '2026-01-01T00:00:00Z')
                """, arguments: [workDir.appendingPathComponent("src").path])
            try db.execute(sql: """
                INSERT INTO assets(id, source_root_id, rel_path, filename, ext, kind, size, mtime,
                                   content_hash, imported_at, deleted)
                VALUES('k1', 'r1', 'k1.jpg', 'k1.jpg', 'jpg', 'jpeg', 10, 0,
                       'hash-k1', '2026-01-01T00:00:00Z', 0)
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

    func testKeywordCountsCarryStableId() throws {
        XCTAssertEqual(try catalog.addKeywords(["Travel", "food"], toAssets: ["k1"]), 2)
        let before = try catalog.keywordCounts()
        XCTAssertEqual(before.count, 2)
        XCTAssertTrue(before.allSatisfy { !$0.id.isEmpty })
        XCTAssertEqual(Set(before.map(\.id)).count, 2)
        let travelId = try XCTUnwrap(before.first { $0.name == "Travel" }?.id)
        XCTAssertFalse(travelId.isEmpty)

        XCTAssertTrue(try catalog.renameKeyword(from: "Travel", to: "Journey"))
        let after = try catalog.keywordCounts()
        XCTAssertEqual(after.count, 2)
        let journey = try XCTUnwrap(after.first { $0.name == "Journey" })
        XCTAssertEqual(journey.id, travelId)
        XCTAssertNil(after.first { $0.name == "Travel" })
        XCTAssertEqual(Set(after.map(\.name)), Set(["Journey", "food"]))
    }

    func testCliKeywordsJsonCarriesId() throws {
        let bin = photonsctlURL
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: bin.path),
                      "expected built binary at \(bin.path)")

        XCTAssertEqual(try catalog.addKeywords(["Travel", "food"], toAssets: ["k1"]), 2)

        let result = try run(["library", "keywords", pkgURL.path, "--json"])
        XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
        let rows = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [[String: Any]],
            "stdout: \(result.stdout)")
        XCTAssertEqual(rows.count, 2)

        var cliIds: [String: String] = [:]
        for row in rows {
            let id = try XCTUnwrap(row["id"] as? String, "stdout: \(result.stdout)")
            let name = try XCTUnwrap(row["name"] as? String, "stdout: \(result.stdout)")
            let count = try XCTUnwrap(row["count"] as? Int, "stdout: \(result.stdout)")
            XCTAssertFalse(id.isEmpty)
            XCTAssertEqual(count, 1)
            cliIds[name] = id
        }
        XCTAssertEqual(Set(cliIds.keys), Set(["Travel", "food"]))
        XCTAssertEqual(Set(cliIds.values).count, 2)

        let expected = try catalog.keywordCounts()
        XCTAssertEqual(expected.count, 2)
        XCTAssertEqual(cliIds, Dictionary(uniqueKeysWithValues: expected.map { ($0.name, $0.id) }))
        XCTAssertTrue(expected.allSatisfy { !$0.id.isEmpty })
    }
}
