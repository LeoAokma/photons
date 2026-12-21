import XCTest
import NonlocalMatchFilter

/// §810 F157: NLMF tiles must overlap in their effective output windows so
/// `acc/wsum` actually blends seam pixels instead of hard-cutting between tiles.
final class NLMFOverlapAudit810Tests: XCTestCase {
    private let W = 512
    /// Shipped default: `NLMFDenoiseJob.options` sets `crop = 4` plane pixels,
    /// which is 8 mosaic pixels per interior side.
    private let cropPlane = 4

    func testAdjacentTilesOverlapAndCoverEveryPixel() throws {
        let width = 2048
        let height = 1024
        let layout = try DenoisePipeline.tileLayout(
            width: width, height: height, mosaicWindow: W, cropPlane: cropPlane)
        let overlap = layout.overlap
        let stride = layout.stride
        print("810 overlap=\(overlap) stride=\(stride) tiles=\(layout.nx)x\(layout.ny)=\(layout.tiles.count)")

        XCTAssertGreaterThanOrEqual(DenoisePipeline.tileOverlapMosaicPixels, 16,
                                    "overlap must be at least 16 mosaic px")
        XCTAssertLessThanOrEqual(DenoisePipeline.tileOverlapMosaicPixels, 32,
                                 "overlap must stay in the 16–32 mosaic px range")
        XCTAssertEqual(overlap, DenoisePipeline.tileOverlapMosaicPixels)
        XCTAssertGreaterThan(overlap, 0, "old scheduler had overlap = 0")
        XCTAssertEqual(stride, W - 2 * cropPlane * 2 - overlap,
                       "stride must leave the explicit overlap between kept windows")

        let row0 = layout.tiles.filter { $0.row == 0 }.sorted { $0.x0 < $1.x0 }
        XCTAssertGreaterThan(row0.count, 1)
        for (a, b) in zip(row0, row0.dropFirst()) {
            let shared = min(a.keptX1, b.keptX1) - max(a.keptX0, b.keptX0)
            XCTAssertGreaterThan(shared, 0,
                                 "adjacent tiles x0=\(a.x0),\(b.x0) have no effective-window overlap")
        }

        let col0 = layout.tiles.filter { $0.column == 0 }.sorted { $0.y0 < $1.y0 }
        XCTAssertGreaterThan(col0.count, 1)
        for (a, b) in zip(col0, col0.dropFirst()) {
            let shared = min(a.keptY1, b.keptY1) - max(a.keptY0, b.keptY0)
            XCTAssertGreaterThan(shared, 0,
                                 "adjacent tiles y0=\(a.y0),\(b.y0) have no effective-window overlap")
        }

        var counts = [Int16](repeating: 0, count: width * height)
        for tile in layout.tiles {
            for y in tile.keptY0..<tile.keptY1 {
                for x in tile.keptX0..<tile.keptX1 {
                    counts[y * width + x] += 1
                }
            }
        }
        let uncovered = counts.reduce(0) { $0 + ($1 == 0 ? 1 : 0) }
        let blended = counts.reduce(0) { $0 + ($1 >= 2 ? 1 : 0) }
        print("810 covered=\(counts.count) uncovered=\(uncovered) blendedPixels(>=2)=\(blended)")
        XCTAssertEqual(uncovered, 0, "every pixel must have at least one tile contribution")
        XCTAssertGreaterThan(blended, 0, "seam region must have two or more tile contributions")

        let first = row0[0]
        let second = row0[1]
        let overlapX0 = max(first.keptX0, second.keptX0)
        let overlapX1 = min(first.keptX1, second.keptX1)
        let seamX = overlapX0 + (overlapX1 - overlapX0) / 2
        let seamY = max(first.keptY0, second.keptY0) + 10
        XCTAssertGreaterThanOrEqual(Int(counts[seamY * width + seamX]), 2,
                                    "seam pixel at (\(seamX),\(seamY)) must blend both tiles")
    }

    func testSmallerThanTileIsSingleTileWithoutCrop() throws {
        let layout = try DenoisePipeline.tileLayout(
            width: 300, height: 200, mosaicWindow: W, cropPlane: cropPlane)
        XCTAssertEqual(layout.tiles.count, 1)
        let tile = try XCTUnwrap(layout.tiles.first)
        XCTAssertEqual(tile.keptX0, 0)
        XCTAssertEqual(tile.keptX1, 300)
        XCTAssertEqual(tile.keptY0, 0)
        XCTAssertEqual(tile.keptY1, 200)
    }

    func testExactTileSizeIsSingleTile() throws {
        let layout = try DenoisePipeline.tileLayout(
            width: W, height: W, mosaicWindow: W, cropPlane: cropPlane)
        XCTAssertEqual(layout.tiles.count, 1,
                       "a frame that fits one tile must not add a second tile just for overlap")
        let tile = try XCTUnwrap(layout.tiles.first)
        XCTAssertEqual(tile.keptX0, 0)
        XCTAssertEqual(tile.keptX1, W)
        XCTAssertEqual(tile.keptY0, 0)
        XCTAssertEqual(tile.keptY1, W)
    }
}
