import XCTest
import Foundation
import PhotonsExport

final class ExportPresetLocation679Tests: XCTestCase {

    private var workDir: URL!
    private var dir: URL!

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-preset-location-679-\(UUID().uuidString)",
                                    isDirectory: true)
        dir = workDir.appendingPathComponent("presets", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let alpha = try ExportPreset(name: "Alpha Web", format: .jpeg, longEdge: 2048, quality: 0.8)
        let beta = try ExportPreset(name: "Beta", format: .png)
        try alpha.data().write(to: dir.appendingPathComponent("Alpha.json"))
        try beta.data().write(to: dir.appendingPathComponent("Beta.json"))
    }

    override func tearDownWithError() throws {
        if let workDir { try? FileManager.default.removeItem(at: workDir) }
    }

    func testAbsolutePathWins() throws {
        let tmpDir = workDir.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let outside = tmpDir.appendingPathComponent("Alpha.json")
        let preset = try ExportPreset(name: "Outside Alpha", format: .tiff)
        try preset.data().write(to: outside)

        let resolved = try XCTUnwrap(ExportPresetLocation.resolve(outside.path, directory: dir))
        XCTAssertEqual(resolved.standardizedFileURL.path, outside.standardizedFileURL.path)
        XCTAssertNotEqual(resolved.standardizedFileURL.path,
                          dir.appendingPathComponent("Alpha.json").standardizedFileURL.path)

        // Tilde-expanded absolute path resolves to itself too.
        let homeRelative = "~/\(UUID().uuidString)-preset-location-check"
        XCTAssertNil(ExportPresetLocation.resolve(homeRelative, directory: dir))
    }

    func testBareFilenameResolvesInDirectory() throws {
        let alpha = dir.appendingPathComponent("Alpha.json").standardizedFileURL
        let beta = dir.appendingPathComponent("Beta.json").standardizedFileURL

        XCTAssertEqual(
            ExportPresetLocation.resolve("Alpha.json", directory: dir)?.standardizedFileURL.path,
            alpha.path)
        XCTAssertEqual(
            ExportPresetLocation.resolve("Alpha", directory: dir)?.standardizedFileURL.path,
            alpha.path)
        XCTAssertEqual(
            ExportPresetLocation.resolve("Beta", directory: dir)?.standardizedFileURL.path,
            beta.path)
        XCTAssertEqual(
            ExportPresetLocation.resolve("Beta.json", directory: dir)?.standardizedFileURL.path,
            beta.path)
        XCTAssertNil(ExportPresetLocation.resolve("Gamma", directory: dir))
    }

    func testMissingOrDirectoryReturnsNil() throws {
        XCTAssertNil(ExportPresetLocation.resolve("Gamma", directory: dir))
        XCTAssertNil(ExportPresetLocation.resolve("Gamma.json", directory: dir))
        XCTAssertNil(ExportPresetLocation.resolve(workDir.appendingPathComponent("nope.json").path,
                                                  directory: dir))

        let dirPreset = dir.appendingPathComponent("DirPreset.json", isDirectory: true)
        try FileManager.default.createDirectory(at: dirPreset, withIntermediateDirectories: true)
        XCTAssertNil(ExportPresetLocation.resolve("DirPreset.json", directory: dir))
        XCTAssertNil(ExportPresetLocation.resolve("DirPreset", directory: dir))
    }
}
