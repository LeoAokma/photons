import CoreImage
import XCTest
@testable import PhotonsPanorama

final class DNGTileTests: XCTestCase {
    func testParallelAndSerialDNGMatchWithPartialTilesAndOrderedProgress() throws {
        let w = 1289, h = 531
        var pixels = [UInt16](repeating: .max, count: w * h * 4)
        for i in 0..<(w*h) {
            pixels[i*4] = UInt16(truncatingIfNeeded: i * 137)
            pixels[i*4+1] = UInt16(truncatingIfNeeded: i / w * 71)
            pixels[i*4+2] = UInt16(truncatingIfNeeded: i % w * 52)
        }
        let image = CIImage(bitmapData:pixels.withUnsafeBytes { Data($0) }, bytesPerRow:w*8,
                            size:CGSize(width:w,height:h), format:.RGBA16, colorSpace:PanoramaEngine.linearSpace)
        let context = CIContext(options:[.workingColorSpace:PanoramaEngine.linearSpace])
        func write(_ policy: DNGProcessingPolicy, plugged: Bool) throws -> Data {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).dng")
            defer { try? FileManager.default.removeItem(at: url) }
            var written = [Int]()
            try LinearDNGWriter.write(image:image, context:context, to:url, primaries:.displayP3, processingPolicy:policy,
                                      externalPower:{ plugged }, didWriteTiles: { count, total in
                written.append(count)
                XCTAssertEqual(total, 18)
            })
            XCTAssertEqual(written, Array(1...18))
            return try Data(contentsOf: url)
        }
        let serial = try write(.economical, plugged:false)
        XCTAssertEqual(try write(.responsive, plugged:true), serial)
    }

    func testCancellationStopsPublishingWithinBatch() {
        let image = CIImage(color:.red).cropped(to:CGRect(x:0,y:0,width:919,height:319))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).dng")
        defer { try? FileManager.default.removeItem(at: url) }
        let token = PanoramaCancellation()
        var written = [Int]()
        XCTAssertThrowsError(try LinearDNGWriter.write(image:image, context:CIContext(), to:url,
            cancellation:token, processingPolicy:.responsive, externalPower:{ true }, didWriteTiles: { n, _ in
                written.append(n)
                token.cancel()
            })) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(written, [1])
    }
}
