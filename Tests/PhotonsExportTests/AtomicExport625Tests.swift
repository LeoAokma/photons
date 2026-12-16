import XCTest
import PhotonsCore
@testable import PhotonsExport

/// 625 — batch export writes through a sibling temp file and installs it atomically, so a cancel or
/// throw mid-encode never leaves a truncated final file and `.overwrite` never destroys the old one.
final class AtomicExport625Tests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-atomic625-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    private func directory(_ name: String = "work") throws -> URL {
        let dir = scratch.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func entryNames(_ dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
    }

    private func image(fill: Float16) -> DisplayImage {
        let w = 8, h = 8
        return DisplayImage(width: w, height: h,
                            rgba: [Float16](repeating: fill, count: w * h * 4),
                            primaries: .displayP3, bitDepth: 8)
    }

    // MARK: writeAtomically

    func testSuccessReplacesFinalOnlyAfterBodyCompletes() throws {
        let dir = try directory()
        let finalURL = dir.appendingPathComponent("out.jpg")
        let oldData = Data("old-bytes".utf8)
        let newData = Data("new-bytes".utf8)
        try oldData.write(to: finalURL)

        var seenTemp: URL?
        let wrote = try BatchExporter.writeAtomically(to: finalURL, cancel: nil) { temp in
            seenTemp = temp
            XCTAssertNotEqual(temp.standardizedFileURL, finalURL.standardizedFileURL)
            XCTAssertEqual(temp.deletingLastPathComponent().standardizedFileURL,
                           dir.standardizedFileURL)
            XCTAssertTrue(temp.lastPathComponent.hasPrefix(".photons-tmp-"))
            XCTAssertEqual(temp.pathExtension, "jpg")
            XCTAssertEqual(try Data(contentsOf: finalURL), oldData,
                           "final must still hold the old bytes while the body runs")
            try newData.write(to: temp)
        }

        XCTAssertTrue(wrote)
        XCTAssertNotNil(seenTemp)
        XCTAssertEqual(try Data(contentsOf: finalURL), newData)
        XCTAssertEqual(try entryNames(dir), ["out.jpg"])
    }

    func testCancelLeavesExistingFileIntact() throws {
        let dir = try directory()
        let finalURL = dir.appendingPathComponent("out.jpg")
        let oldData = Data("old-bytes".utf8)
        try oldData.write(to: finalURL)
        let token = CancellationToken()
        var seenTemp: URL?

        let wrote = try BatchExporter.writeAtomically(to: finalURL, cancel: token) { temp in
            seenTemp = temp
            try Data("partial".utf8).write(to: temp)
            token.cancel()
        }

        XCTAssertFalse(wrote)
        XCTAssertEqual(try Data(contentsOf: finalURL), oldData)
        if let seenTemp {
            XCTAssertFalse(FileManager.default.fileExists(atPath: seenTemp.path))
        } else {
            XCTFail("body did not run")
        }
        XCTAssertEqual(try entryNames(dir), ["out.jpg"])
    }

    func testThrowLeavesExistingFileIntactAndRethrows() throws {
        let dir = try directory()
        let finalURL = dir.appendingPathComponent("out.jpg")
        let oldData = Data("old-bytes".utf8)
        try oldData.write(to: finalURL)
        struct BodyFailure: Error, Equatable {}
        var seenTemp: URL?

        XCTAssertThrowsError(
            try BatchExporter.writeAtomically(to: finalURL, cancel: nil) { temp in
                seenTemp = temp
                try Data("half".utf8).write(to: temp)
                throw BodyFailure()
            }
        ) { error in
            XCTAssertEqual(error as? BodyFailure, BodyFailure())
        }

        XCTAssertEqual(try Data(contentsOf: finalURL), oldData)
        if let seenTemp {
            XCTAssertFalse(FileManager.default.fileExists(atPath: seenTemp.path))
        } else {
            XCTFail("body did not run")
        }
        XCTAssertEqual(try entryNames(dir), ["out.jpg"])
    }

    // MARK: batch overwrite

    func testBatchOverwriteIsAtomicAndLeavesNoTemps() throws {
        let dir = try directory("out")
        let preset = ExportPreset(format: .png, conflict: .overwrite, metadataLevel: .none)
        let item = ExportItem(id: "id-shot", name: "shot")

        let first = BatchExporter.run(items: [item], preset: preset, outputDirectory: dir,
                                      render: { _, _ in self.image(fill: 0.25) })
        XCTAssertEqual(first.written.count, 1)
        let finalURL = try XCTUnwrap(first.outcomes.first?.fileURL)
        XCTAssertEqual(finalURL, dir.appendingPathComponent("shot.png"))
        XCTAssertEqual(try entryNames(dir), ["shot.png"])

        let secondImage = image(fill: 0.75)
        let second = BatchExporter.run(items: [item], preset: preset, outputDirectory: dir,
                                       render: { _, _ in secondImage })
        XCTAssertEqual(second.written.count, 1)
        XCTAssertEqual(try entryNames(dir), ["shot.png"])

        let referenceDir = try directory("ref")
        let reference = BatchExporter.run(items: [item], preset: preset,
                                          outputDirectory: referenceDir,
                                          render: { _, _ in secondImage })
        XCTAssertEqual(reference.written.count, 1)
        let referenceURL = try XCTUnwrap(reference.outcomes.first?.fileURL)
        XCTAssertEqual(try Data(contentsOf: finalURL), try Data(contentsOf: referenceURL),
                       "the overwritten file must be exactly the second export")
    }
}
