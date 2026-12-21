import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import PhotonsExport
import PhotonsCore

/// 799 — export XMP fixes: baked geometry, SDR curve domain, white balance per axis and
/// stale tag removal.
final class XMPAudit799Tests: XCTestCase {

    private func reparse(_ edit: EditModel,
                         _ context: XMPWriteContext = XMPWriteContext()) throws
        -> (metadata: CGImageMetadata, report: XMPExportReport) {
        let (metadata, report) = try XMPWriter.makeMetadata(for: edit, context: context)
        let data = try XMPWriter.xmpData(metadata)
        guard let back = CGImageMetadataCreateFromXMPData(data as CFData) else {
            XCTFail("packet did not parse")
            throw XMPExportError.xmpSerializationFailed
        }
        return (back, report)
    }

    private func assertClose(_ actual: Double?, _ expected: Double, _ label: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        guard let actual else {
            XCTFail("\(label): missing", file: file, line: line)
            return
        }
        XCTAssertEqual(actual, expected, accuracy: 1e-6, label, file: file, line: line)
    }

    // MARK: - F188: geometry already baked into exported pixels

    func testBakedGeometryOmitsCropAndOrientationKeys() throws {
        var edit = EditModel.neutral
        edit.geometry.crop = NormalizedRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4)
        edit.geometry.rotationDegrees = 12.5
        edit.geometry.flipHorizontal = true
        edit.geometry.quarterTurns = 1

        // Seed the source packet with the unbaked geometry keys; the baked output must remove them.
        let stale = try XMPWriter.makeMetadata(for: edit).metadata
        XCTAssertNotNil(XMPReadback.tag(stale, "crs:HasCrop"))
        XCTAssertNotNil(XMPReadback.tag(stale, "crs:CropLeft"))
        XCTAssertNotNil(XMPReadback.tag(stale, "tiff:Orientation"))

        let source = SourceMetadata(xmp: stale)
        let context = ExportMetadataContext(level: .all, source: source, edit: edit,
                                            embedXMP: true)
        let metadata = try XCTUnwrap(context.xmpMetadata(outputWidth: 120, outputHeight: 90,
                                                          format: .jpeg))
        let data = try XMPWriter.xmpData(metadata)
        let back = try XCTUnwrap(CGImageMetadataCreateFromXMPData(data as CFData))

        for path in ["crs:HasCrop", "crs:CropLeft", "crs:CropTop", "crs:CropRight",
                     "crs:CropBottom", "crs:CropAngle"] {
            XCTAssertNil(XMPReadback.tag(back, path), "\(path) must not be written for baked pixels")
        }
        XCTAssertNil(XMPReadback.tag(back, "tiff:Orientation"),
                     "baked geometry must drop the orientation tag")
    }

    func testBakesGeometryContextReportsAndSkipsGeometry() throws {
        var edit = EditModel.neutral
        edit.geometry.crop = NormalizedRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4)
        edit.geometry.rotationDegrees = 10
        edit.geometry.flipVertical = true
        let (m, report) = try reparse(edit, XMPWriteContext(bakesGeometry: true))
        for path in ["crs:HasCrop", "crs:CropLeft", "crs:CropTop", "crs:CropRight",
                     "crs:CropBottom", "crs:CropAngle", "tiff:Orientation"] {
            XCTAssertNil(XMPReadback.tag(m, path), path)
        }
        XCTAssertTrue(report.notes.contains { $0.localizedCaseInsensitiveContains("baked") },
                      "notes must mention baked geometry: \(report.notes)")

        // Sidecar / unbaked path keeps the old geometry mapping (default false).
        let (unbaked, _) = try reparse(edit)
        XCTAssertNotNil(XMPReadback.tag(unbaked, "crs:HasCrop"))
        XCTAssertNotNil(XMPReadback.tag(unbaked, "crs:CropLeft"))
        XCTAssertNotNil(XMPReadback.tag(unbaked, "tiff:Orientation"))
    }

    // MARK: - F189: curves are mapped from the SDR axis half to 0…255

    func testCurveUsesSDRDisplayDomain() throws {
        var edit = EditModel.neutral
        edit.curve.white = [CurvePoint(u: 0, v: 0), CurvePoint(u: 0.5, v: 0.5)]
        let (m, _) = try reparse(edit)
        let items = try XCTUnwrap(XMPReadback.strings(m, "crs:ToneCurvePV2012"))
        XCTAssertEqual(items, ["0, 0", "255, 255"],
                       "u=0.5 is display white and must map to 255, not 128")
    }

    func testHDRCurveIsOmittedWithNote() throws {
        for points in [
            [CurvePoint(u: 0, v: 0), CurvePoint(u: 0.6, v: 0.6)],
            [CurvePoint(u: 0, v: 0), CurvePoint(u: 0.4, v: 0.6)],
        ] {
            var edit = EditModel.neutral
            edit.curve.white = points
            let (m, report) = try reparse(edit)
            XCTAssertNil(XMPReadback.tag(m, "crs:ToneCurvePV2012"),
                         "a curve with an HDR point cannot be written to crs:")
            XCTAssertTrue(report.notes.contains { $0.contains("HDR") },
                          "notes must explain the omission: \(report.notes)")
        }
    }

    // MARK: - F190: white balance per axis without an as-shot anchor

    func testExplicitWhiteBalanceWritesCrsWithoutAsShotAnchor() throws {
        var edit = EditModel.neutral
        edit.light.temperature = 5200
        edit.light.tint = 12
        let (m, _) = try reparse(edit, XMPWriteContext(asShot: nil))
        assertClose(XMPReadback.double(m, "crs:Temperature"), 5200, "crs:Temperature")
        assertClose(XMPReadback.double(m, "crs:Tint"), 12, "crs:Tint")
        assertClose(XMPReadback.double(m, "photons:temperature"), 5200, "photons:temperature")
        assertClose(XMPReadback.double(m, "photons:tint"), 12, "photons:tint")
        XCTAssertEqual(XMPReadback.string(m, "crs:WhiteBalance"), "Custom")
    }

    func testReturningToAsShotRemovesStaleTemperatureAndTintTags() throws {
        var edit = EditModel.neutral
        edit.light.temperature = 5200
        edit.light.tint = 12
        let first = try XMPWriter.makeMetadata(for: edit, context: XMPWriteContext(asShot: nil)).metadata
        XCTAssertNotNil(XMPReadback.tag(first, "photons:temperature"))
        XCTAssertNotNil(XMPReadback.tag(first, "photons:tint"))
        XCTAssertNotNil(XMPReadback.tag(first, "crs:Temperature"))
        XCTAssertNotNil(XMPReadback.tag(first, "crs:Tint"))

        let neutral = try XMPWriter.makeMetadata(for: .neutral, existing: first,
                                                 context: XMPWriteContext(asShot: nil)).metadata
        for path in ["photons:temperature", "photons:tint", "crs:Temperature", "crs:Tint"] {
            XCTAssertNil(XMPReadback.tag(neutral, path), "\(path) must be removed when returning to as-shot")
        }
        XCTAssertEqual(XMPReadback.string(neutral, "crs:WhiteBalance"), "As Shot")
    }

    func testWhiteBalanceAxesUseAnchorIndependently() throws {
        var edit = EditModel.neutral
        edit.light.temperature = 6000
        let anchor = WhiteBalanceAnchor(temperature: 5200, tint: 10)
        let (m, _) = try reparse(edit, XMPWriteContext(asShot: anchor))
        assertClose(XMPReadback.double(m, "crs:Temperature"), 6000, "explicit temperature")
        assertClose(XMPReadback.double(m, "crs:Tint"), 10, "anchored tint")
        assertClose(XMPReadback.double(m, "photons:temperature"), 6000, "photons:temperature")
        XCTAssertNil(XMPReadback.tag(m, "photons:tint"))
        XCTAssertEqual(XMPReadback.string(m, "crs:WhiteBalance"), "Custom")
    }
}
