import XCTest
import CoreGraphics
@testable import PhotonsCatalog

/// 799 (F192) — XMP number parsing: trim, reject non-finite / non-representable values (returning
/// nil so the EXIF fallback can run), and parse rational strings.
final class MetadataAudit799Tests: XCTestCase {

    private func metadata(_ path: String, _ value: String) -> CGImageMetadata {
        let md = CGImageMetadataCreateMutable()
        var error: Unmanaged<CFError>?
        for (uri, prefix) in [
            ("http://ns.adobe.com/exif/1.0/", "exif"),
            ("http://ns.adobe.com/xap/1.0/", "xmp"),
        ] {
            _ = CGImageMetadataRegisterNamespaceForPrefix(md, uri as CFString,
                                                          prefix as CFString, &error)
        }
        XCTAssertTrue(CGImageMetadataSetValueWithPath(md, nil, path as CFString,
                                                       value as CFString), path)
        return md
    }

    func testWhitespaceIsTrimmed() {
        let intMD = metadata("exif:PhotographicSensitivity", " 400 ")
        XCTAssertEqual(MetadataReader.intXMP(intMD, "exif:PhotographicSensitivity"), 400)

        let doubleMD = metadata("exif:FNumber", " 2.8 ")
        XCTAssertEqual(MetadataReader.doubleXMP(doubleMD, "exif:FNumber") ?? 0, 2.8, accuracy: 1e-9)
    }

    func testNonFiniteDoubleReturnsNil() {
        for raw in ["nan", "inf", "-inf", "NaN", "Infinity"] {
            let md = metadata("exif:FNumber", raw)
            XCTAssertNil(MetadataReader.doubleXMP(md, "exif:FNumber"),
                         "\(raw) must be rejected")
        }
    }

    func testNonFiniteAndHugeIntReturnNil() {
        for raw in ["nan", "inf", "-inf", "1e300", "-1e300"] {
            let md = metadata("exif:PhotographicSensitivity", raw)
            XCTAssertNil(MetadataReader.intXMP(md, "exif:PhotographicSensitivity"),
                         "\(raw) must return nil instead of trapping or becoming 0")
        }
    }

    func testRationalDoubleIsParsed() {
        for (raw, expected) in [("50/1", 50.0), ("50/2", 25.0), ("1/4", 0.25)] {
            let md = metadata("exif:FocalLength", raw)
            XCTAssertEqual(MetadataReader.doubleXMP(md, "exif:FocalLength") ?? 0,
                           expected, accuracy: 1e-9, raw)
        }
        let zeroDenominator = metadata("exif:FocalLength", "50/0")
        XCTAssertNil(MetadataReader.doubleXMP(zeroDenominator, "exif:FocalLength"))
    }

    func testFractionalIntRoundsAndNonIntegerStillWorks() {
        // The old `Int(Double(_) ?? 0)` rounded through Int(_:); keep exact rounding semantics
        // for a finite decimal while rejecting out-of-range values.
        let md = metadata("xmp:Rating", "4.0")
        XCTAssertEqual(MetadataReader.intXMP(md, "xmp:Rating"), 4)
        let fraction = metadata("xmp:Rating", "4.6")
        XCTAssertEqual(MetadataReader.intXMP(fraction, "xmp:Rating"), 5)
    }
}
