import XCTest
@testable import PhotonsPanorama

final class PanoramaAxisBindingTests: XCTestCase {
    func testGroupMergeAndIndependentRemoval() {
        var b = PanoramaAxisBindings()
        b.bind([0,2], on: .row)
        b.bind([1,2], on: .row)
        b.bind([0,3], on: .column)
        XCTAssertEqual(b.rows, [[0,1,2]])
        XCTAssertEqual(b.columns, [[0,3]])
        b.remove([0,1,2], on: .row)
        XCTAssertTrue(b.rows.isEmpty)
        XCTAssertEqual(b.columns, [[0,3]])
    }

    func testRowsColumnsAndCrossedConstraintsUseActualSlices() throws {
        let w = 144, h = 112, stride = 280
        var state: UInt64 = 71
        let scene = (0..<(stride*230)).map { _ -> Double in
            state = state &* 6364136223846793005 &+ 1
            return Double(state >> 32) / Double(UInt32.max)
        }
        // Interleave two rows in input order.
        func verify(_ points: [(Int, Int)], _ bindings: PanoramaAxisBindings,
                    hints: [Int: PanoramaShiftPosition] = [:]) throws {
            let low = points.map { x,y in
                GrayRaster(width: w,height: h,values: (0..<h).flatMap { v in
                    let start = (v+y)*stride+x
                    return scene[start..<(start+w)]
                })
            }
            let high = low.map { image in
                GrayRaster(width: 2*w,height: 2*h,values: (0..<2*h).flatMap { y in
                    (0..<2*w).map { x in image.values[y/2*w+x/2] }
                })
            }
            var messages: [String] = []
            let r = try PanoramaSliceRegistration.solve(fine: high,coarse: low,positions: hints,pixelsPerMM: CGSize(width: 4, height: 4),
                bindings: bindings,cancellation: .init(),progress: { messages.append($0) })
            XCTAssertEqual(messages.count, 3, "two runs and one composite-to-composite match")
            for (i,p) in points.enumerated() {
                XCTAssertEqual(r.origins[i].x, Double(2*(p.0-points[0].0)), accuracy: 0.6)
                XCTAssertEqual(r.origins[i].y, Double(2*(p.1-points[0].1)), accuracy: 0.6)
            }
        }
        for axes in [[PanoramaAxisBindings.Axis.row],[.column],[.row,.column]] {
            var b = PanoramaAxisBindings()
            if axes.contains(.row) { b.bind([1,3],on:.row); b.bind([0,2],on:.row) }
            if axes.contains(.column) { b.bind([0,3],on:.column); b.bind([1,2],on:.column) }
            try verify([(40,32),(0,0),(0,32),(40,0)], b)
        }
        var mixed = PanoramaAxisBindings()
        mixed.bind([0,1],on:.row)
        mixed.bind([2,3],on:.column)
        try verify([(0,0),(40,0),(80,12),(80,44)], mixed,
                   hints: [1:.init(x:20), 3:.init(x:40,y:-22)])
    }

    func testNineRealFramesNeedOnlyThreeRowBindings() throws {
        guard let input = ProcessInfo.processInfo.environment["PHOTONS_NYC_BINDINGS_DIR"] else {
            throw XCTSkip("Set PHOTONS_NYC_BINDINGS_DIR to the nine 3FR originals for the field regression.")
        }
        let folder = URL(fileURLWithPath: input)
        let urls = (1172...1180).reversed().map { folder.appendingPathComponent(String(format: "B%07d.3FR", $0)) }
        var b = PanoramaAxisBindings()
        for start in [0,3,6] { b.bind(Set(start...start+2), on: .row) }
        let p = try PanoramaEngine().analyze(urls: urls, axisBindings: b)
        XCTAssertEqual(p.sources.map(\.url), urls)
        XCTAssertTrue(p.isRegistered)
        XCTAssertNil(p.warps)
        XCTAssertEqual(p.size.width, 24_950, accuracy: 120)
        XCTAssertEqual(p.size.height, 17_950, accuracy: 120)
        for start in [0,3,6] {
            let rightward = start == 3 ? -1.0 : 1.0
            for i in start..<start+2 {
                XCTAssertEqual((p.origins[i+1].x - p.origins[i].x)*rightward, 6650, accuracy: 150)
                XCTAssertLessThan(abs(p.origins[i+1].y - p.origins[i].y), 50)
            }
        }
    }

    func testThinMarginsNeedIndependentEvidenceOnBothStrips() throws {
        let w = 936, h = 192, dx = 8, dy = 146, stride = w + 64
        var seed: UInt64 = 23
        let world = (0..<(stride * (h + dy))).map { _ -> Double in
            seed = seed &* 6364136223846793005 &+ 1
            return Double(seed >> 32) / Double(UInt32.max)
        }
        func frame(_ offset: Int, y: Int, oneRegion: Bool = false, conflicting: Bool = false) -> GrayRaster {
            GrayRaster(width: w, height: h, values: (0..<h).flatMap { v in
                (0..<w).map { u in
                    if oneRegion && u >= w/3-32 { return 0.25 }
                    let shift = conflicting && u >= 2*w/3 ? 16 : 0
                    return world[(v+y)*stride + u+offset+shift]
                }
            })
        }
        func transposed(_ g: GrayRaster) -> GrayRaster {
            GrayRaster(width: g.height, height: g.width, values: (0..<g.width).flatMap { x in
                (0..<g.height).map { y in g.values[y*g.width+x] }
            })
        }
        func align(_ a: GrayRaster, _ b: GrayRaster, _ axis: PanoramaAxisBindings.Axis) throws -> CGPoint? {
            try PanoramaStripOverlap.match(a, b, axis: axis, expected: .init(), radius: 8,
                                           cancellation: .init())?.offset
        }
        let a = frame(0, y: 0), b = frame(dx, y: dy)
        let row = try XCTUnwrap(align(a, b, .row))
        XCTAssertEqual(row.x, Double(dx), accuracy: 0.25)
        XCTAssertEqual(row.y, Double(dy), accuracy: 0.25)
        let column = try XCTUnwrap(align(transposed(b), transposed(a), .column))
        XCTAssertEqual(column.x, Double(-dy), accuracy: 0.25)
        XCTAssertEqual(column.y, Double(-dx), accuracy: 0.25)
        XCTAssertNil(try align(frame(0, y: 0, oneRegion: true), frame(dx, y: dy, oneRegion: true), .row))
        XCTAssertNil(try align(a, frame(dx, y: dy, conflicting: true), .row))
    }

    func testNineBoardwalkFramesWithThinOverlap() throws {
        guard let input = ProcessInfo.processInfo.environment["PHOTONS_NYC_BINDINGS_DIR"] else {
            throw XCTSkip("Set PHOTONS_NYC_BINDINGS_DIR to the field capture directory.")
        }
        let folder = URL(fileURLWithPath: input)
        let urls = (1194...1202).reversed().map { folder.appendingPathComponent(String(format: "B%07d.3FR", $0)) }
        guard urls.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else {
            throw XCTSkip("This capture directory does not contain the second field sequence.")
        }
        var bindings = PanoramaAxisBindings()
        for i in [0,3,6] { bindings.bind(Set(i...i+2), on: .row) }
        XCTAssertThrowsError(try PanoramaEngine().analyze(urls: urls, axisBindings: bindings))
        let plan = try PanoramaEngine().analyze(urls: urls, axisBindings: bindings, allowLowConfidence: true)
        let seam = try XCTUnwrap(plan.lowConfidenceSeams.first)
        XCTAssertEqual(plan.lowConfidenceSeams.count, 1)
        XCTAssertEqual(seam.first, [3,4,5])
        XCTAssertEqual(seam.second, [6,7,8])
        XCTAssertEqual(seam.overlapFraction, 0.03, accuracy: 0.01)
        XCTAssertEqual(plan.sources.map(\.url), urls)
        XCTAssertTrue(plan.isRegistered)
        XCTAssertNil(plan.warps)
        XCTAssertEqual(plan.size.width, 25_055, accuracy: 40)
        XCTAssertEqual(plan.size.height, 20_990, accuracy: 40)
        // Independent feature measurements on corresponding original-frame margins at 1024px.
        let scale = plan.sources[0].size.width / 1024
        for (middle, lower, x, y) in [(5,6,-6.8,745.0),(4,7,-4.3,745.1),(3,8,-2.1,745.6)] {
            XCTAssertEqual(plan.origins[lower].x-plan.origins[middle].x, x*scale, accuracy: 22)
            XCTAssertEqual(plan.origins[lower].y-plan.origins[middle].y, y*scale, accuracy: 22)
        }
    }

    func testBlankImagesAndOutOfRangeBindingsCannotCreateAPlan() {
        let g = GrayRaster(width: 100,height: 100,values: Array(repeating: 0.25,count: 10000))
        var b = PanoramaAxisBindings()
        for other in [1,3] {
            b.bind([0,other],on:.row)
            XCTAssertThrowsError(try PanoramaSliceRegistration.solve(fine: [g,g],coarse: [g,g],
                positions: [0:.init(x:0,y:0),1:.init(x:20,y:0)],pixelsPerMM: CGSize(width:1,height:1),
                bindings: b,cancellation: .init(),progress: { _ in }))
        }
    }
}
