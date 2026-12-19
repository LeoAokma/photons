import XCTest
import PhotonsCore
@testable import PhotonsExport
@testable import PhotonsUI

/// 787 — the export sheet model's pre-export size estimate text.
@MainActor
final class ExportSheetSizeEstimateTests: XCTestCase {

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
            .appendingPathComponent("photons-size-estimate-ui-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    private func model() -> ExportSheetModel {
        ExportSheetModel(presetStore: ExportPresetStore(directory: scratch),
                         draftStore: MemoryDraftStore())
    }

    private func syntheticLinear(width: Int, height: Int) -> LinearImage {
        var rgba = [Float16](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let o = (y * width + x) * 4
                var h = UInt32(truncatingIfNeeded: x) &* 0x9E37_79B1
                h ^= UInt32(truncatingIfNeeded: y) &* 0x85EB_CA77
                h ^= h >> 16
                h &*= 0x7FEB_352D
                h ^= h >> 15
                rgba[o] = Float16(Double(h & 0xFF) / 255)
                rgba[o + 1] = Float16(Double((h >> 8) & 0xFF) / 255)
                rgba[o + 2] = Float16(Double((h >> 16) & 0xFF) / 255)
                rgba[o + 3] = 1
            }
        }
        return LinearImage(width: width, height: height, rgba: rgba,
                           colorSpace: "extendedLinearSRGB", decoderVersion: "8")
    }

    /// ⑦ — a format change must recompute the text.
    func testEstimateRefreshesAndChangesWithFormat() {
        let sheet = model()
        sheet.setHDR(false)
        sheet.setQuality(0.9)
        sheet.selectFormat(.jpeg)
        sheet.sizeEstimateImageForTesting = syntheticLinear(width: 640, height: 480)
        sheet.selectionNatives = [ImageSize(width: 640, height: 480)]
        sheet.refreshSizeEstimate()

        let jpeg = sheet.sizeEstimateText
        XCTAssertNotNil(jpeg)
        XCTAssertTrue(jpeg?.contains("≈") == true, "JPG text: \(jpeg ?? "nil")")

        sheet.selectFormat(.png)
        sheet.refreshSizeEstimate()
        let png = sheet.sizeEstimateText
        XCTAssertNotNil(png)
        XCTAssertTrue(png?.contains("≈") == true, "PNG text: \(png ?? "nil")")
        XCTAssertNotEqual(jpeg, png, "JPEG and PNG must not report the same measured estimate")
        print("787 sheet · jpeg \(jpeg ?? "nil") · png \(png ?? "nil")")
    }

    /// ⑧ — without a frame the row stays unchanged (`sizeEstimateText == nil`).
    func testWithoutImageEstimateIsNil() {
        let sheet = model()
        sheet.selectionNatives = [ImageSize(width: 4000, height: 3000)]
        sheet.refreshSizeEstimate()
        XCTAssertNil(sheet.sizeEstimateText)
    }
}
