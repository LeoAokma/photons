import XCTest
import PhotonsCore
@testable import PhotonsExport
@testable import PhotonsUI

/// 786 — the sheet's TIFF compression row: TIFF only, and 16-bit falls back from JPEG.
@MainActor
final class TIFFCompressionSheetTests: XCTestCase {

    final class MemoryDraftStore: ExportDraftPersistence.Store {
        var values: [String: Data] = [:]
        func exportDraftData(forKey key: String) -> Data? { values[key] }
        func setExportDraftData(_ data: Data?, forKey key: String) {
            if let data { values[key] = data } else { values.removeValue(forKey: key) }
        }
    }

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-tiff-sheet-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    private func model() -> ExportSheetModel {
        ExportSheetModel(presetStore: ExportPresetStore(directory: scratch),
                         draftStore: MemoryDraftStore())
    }

    func testCompressionRowOnlyAppearsForTIFF() {
        let sheet = model()
        XCTAssertEqual(sheet.preset.format, .heic)
        XCTAssertFalse(sheet.showsTIFFCompression)

        sheet.setHDR(false)
        sheet.selectFormat(.tiff)
        XCTAssertTrue(sheet.showsTIFFCompression)
        XCTAssertEqual(sheet.preset.effectiveBitDepth, 8)
        XCTAssertEqual(sheet.tiffCompressionChoices,
                       [.zip, .lzw, .uncompressed, .jpeg])
        XCTAssertEqual(sheet.preset.tiffCompression, .zip)

        sheet.selectTIFFCompression(.lzw)
        XCTAssertEqual(sheet.preset.tiffCompression, .lzw)
        sheet.selectTIFFCompression(.zip)
        XCTAssertEqual(sheet.preset.tiffCompression, .zip)

        sheet.selectFormat(.png)
        XCTAssertFalse(sheet.showsTIFFCompression)
    }

    func testSwitchingTo16BitResetsJPEGCompression() {
        let sheet = model()
        sheet.setHDR(false)
        sheet.selectFormat(.tiff)
        sheet.selectTIFFCompression(.jpeg)
        XCTAssertEqual(sheet.preset.tiffCompression, .jpeg)

        sheet.selectBitDepth(16)
        XCTAssertEqual(sheet.preset.effectiveBitDepth, 16)
        XCTAssertEqual(sheet.preset.tiffCompression, .zip)
        XCTAssertEqual(sheet.tiffCompressionChoices, [.zip, .lzw, .uncompressed])

        sheet.selectTIFFCompression(.jpeg)
        XCTAssertEqual(sheet.preset.tiffCompression, .zip,
                       "JPEG is illegal at 16-bit and must be ignored")
    }
}
