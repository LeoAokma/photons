import XCTest
import AppKit
import PhotonsCore
@testable import PhotonsUI

/// 613 — 红圈比卡片读数大 45 %。
///
/// The report measured `ring = 69.650 pt` against `2 × radius × shortEdgePoints = 48 pt` at both
/// 100 % and 25 %, the same constant `1.4510`. The investigation below shows the two short-edge
/// sources are **equal** (both 1000 source px here), so the factor was not a scale-base mismatch:
/// it is `√2 × (1 + halo / r)` — `healRingDiameter` read the polygon's **bounding-box diagonal**
/// (a circle's diagonal is `√2 ×` its diameter) and the 1.25-texel containment halo supplied the
/// remaining 2.6 %. 613 makes the ring report the card's nominal diameter.
///
/// The projection is the shipped `LoupeFraming.mapping`, the clicks go through the real
/// `LoupeController.addHealSpot(atViewPoint:)`, and the window is a real `NSWindow`.
@MainActor
final class HealRingScale613Tests: XCTestCase {

    private var workDir: URL!
    private var windows: [NSWindow] = []

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-heal-613-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for window in windows { window.orderOut(nil) }
        windows.removeAll()
        HealBrush607.ringUsesPreset = false
        HealBrush612.hoverUsesSelectedSpot = false
        HealBrush612.remembersLastSize = false
        HealRingScale613.reportsBoundingBoxDiagonal = false
        if let workDir { try? FileManager.default.removeItem(at: workDir) }
    }

    // MARK: - harness

    /// 1600×1000 keeps fit / 100 % / 400 % inside `HealSpot.radiusRange`, and — deliberately — no
    /// ingested frame is installed, so the 610 document cap is `nil`. These cases are about the ring
    /// scale, not the 150 px cap (610 owns that).
    private func makeLoupe() throws -> (loupe: LoupeController, session: CatalogSession) {
        let (session, _) = try CropUITestSupport.makeSession(in: workDir, width: 1600, height: 1000)
        let loupe = LoupeController(session: session)
        loupe.autoRenderEnabled = false
        loupe.collectsHistogram = false
        let window = TestWindows.make(contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
                                      styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = loupe.view
        loupe.canvasView.frame = window.contentLayoutRect
        windows.append(window)
        TestWindows.show(window)
        loupe.view.layoutSubtreeIfNeeded()
        CropUITestSupport.pump(0.05)
        return (loupe, session)
    }

    private func centre(_ loupe: LoupeController) -> CGPoint {
        CGPoint(x: loupe.canvasView.bounds.midX, y: loupe.canvasView.bounds.midY)
    }

    private func setZoom(_ loupe: LoupeController, _ zoom: Double?) {
        if let zoom {
            loupe.zoom(to: zoom, aroundView: centre(loupe))
        } else {
            loupe.zoomToFit()
        }
        loupe.view.layoutSubtreeIfNeeded()
        CropUITestSupport.pump(0.05)
    }

    private func shortEdgePoints(_ session: CatalogSession) throws -> Double {
        try XCTUnwrap(session.healPhotoShortEdgePoints?())
    }

    private func spot(_ id: String, in session: CatalogSession) throws -> HealSpot {
        try XCTUnwrap(session.edit.healSpots.first { $0.id == id })
    }

    private func setKeystone(_ session: CatalogSession) {
        let keystone = PerspectiveMap(vertical: -0.15 * 100 / 0.21, horizontal: 0)
        XCTAssertEqual(keystone.verticalStrength, 0.15, accuracy: 1e-12)
        session.applyEdit {
            $0.geometry = GeometryGroup(crop: .full,
                                        perspectiveVertical: keystone.vertical)
        }
    }

    /// The ellipse's own axes: twice the max/min vertex distance from the polygon's centroid. A
    /// tilted ellipse (a keystone's centre is sheared, not just stretched) has a near-square bbox even
    /// when its major/minor differ, so the shape is measured radially, exactly as 611 does.
    private func radialAxes(_ polygon: [CGPoint])
        -> (major: Double, minor: Double, ratio: Double) {
        guard !polygon.isEmpty else { return (0, 0, 1) }
        let n = CGFloat(polygon.count)
        let centre = polygon.reduce(CGPoint.zero) {
            CGPoint(x: $0.x + $1.x / n, y: $0.y + $1.y / n)
        }
        var maxDistance = 0.0, minDistance = Double.infinity
        for point in polygon {
            let dx = Double(point.x - centre.x), dy = Double(point.y - centre.y)
            let distance = (dx * dx + dy * dy).squareRoot()
            maxDistance = max(maxDistance, distance)
            minDistance = min(minDistance, distance)
        }
        guard minDistance.isFinite, minDistance > 1e-9 else { return (0, 0, 1) }
        return (2 * maxDistance, 2 * minDistance, maxDistance / minDistance)
    }

    private func polygonArea(_ polygon: [CGPoint]) -> Double {
        var area = 0.0
        var j = polygon.count - 1
        for i in 0..<polygon.count {
            area += Double(polygon[j].x * polygon[i].y - polygon[i].x * polygon[j].y)
            j = i
        }
        return abs(area) / 2
    }

    // MARK: - 1. the ring's diameter is the card's diameter

    func testTheRingDiameterEqualsTheCardsPoints() throws {
        let (loupe, session) = try makeLoupe()
        session.healTool = true
        session.selectedHealSpotID = nil

        for (label, zoom) in [("fit", nil), ("100%", 1.0), ("400%", 4.0)] as [(String, Double?)] {
            setZoom(loupe, zoom)
            session.applyEdit { $0.healSpots = [] }
            session.selectedHealSpotID = nil

            let landed = try XCTUnwrap(loupe.addHealSpot(atViewPoint: centre(loupe)))
            let current = try spot(landed.id, in: session)
            let short = try shortEdgePoints(session)
            let row = HealCardPanel.pointRadius(of: current, shortEdgePoints: short)
            let diameter = try XCTUnwrap(loupe.healRingDiameter)
            let live = Double(loupe.canvasView.brushRing.ringDiameter)
            let expected = 2 * current.radius * short

            print(String(format: "HEAL613 T1 %@ radius=%.9f short=%.3f row=%.3f "
                         + "diameter=%.4f live=%.4f expected=%.4f",
                         label, current.radius, short, row, diameter, live, expected))
            XCTAssertEqual(diameter, expected, accuracy: 0.5,
                           "\(label): 圈直径必须是 2 × radius × shortEdgePoints")
            // The card row shows the radius in points, so the circle's diameter is its double.
            XCTAssertEqual(diameter, 2 * row, accuracy: 0.5,
                           "\(label): 圈直径必须是卡片行读数的 2 ×（行读的是半径）")
            XCTAssertEqual(live, diameter, accuracy: 0.01,
                           "\(label): 两个直径 getter 必须是同一个数")
        }
    }

    // MARK: - 2. a 24 pt circle is 24 pt on screen

    func testACircleOfTwentyFourPointsIsTwentyFourPointsOnScreen() throws {
        let (loupe, session) = try makeLoupe()
        session.healTool = true
        session.selectedHealSpotID = nil

        for (label, zoom) in [("fit", nil), ("100%", 1.0)] as [(String, Double?)] {
            setZoom(loupe, zoom)
            session.applyEdit { $0.healSpots = [] }
            session.selectedHealSpotID = nil

            let point = centre(loupe)
            loupe.pointerMoved(to: point)
            loupe.refreshHealRing()
            let hoverDiameter = try XCTUnwrap(loupe.healRingDiameter)
            let hoverRadius = try XCTUnwrap(loupe.healRingRadiusInPoints)

            let landed = try XCTUnwrap(loupe.addHealSpot(atViewPoint: point))
            let landedDiameter = try XCTUnwrap(loupe.healRingDiameter)
            let landedRadius = try XCTUnwrap(loupe.healRingRadiusInPoints)
            let short = try shortEdgePoints(session)
            let row = HealCardPanel.pointRadius(of: try spot(landed.id, in: session),
                                               shortEdgePoints: short)

            print(String(format: "HEAL613 T2 %@ hoverR=%.4f hoverD=%.4f "
                         + "landedR=%.4f landedD=%.4f row=%.4f",
                         label, hoverRadius, hoverDiameter, landedRadius, landedDiameter, row))
            XCTAssertEqual(row, CatalogSession.defaultHealRadiusPoints, accuracy: 0.5,
                           "\(label): 新点就是 24 pt（卡片读数是半径）")
            XCTAssertEqual(hoverRadius, 24, accuracy: 0.5,
                           "\(label): 悬停圈半径必须是 24 pt")
            XCTAssertEqual(landedRadius, 24, accuracy: 0.5,
                           "\(label): 画出/落点的圈半径必须是 24 pt")
            XCTAssertEqual(hoverDiameter, 48, accuracy: 0.5,
                           "\(label): 24 pt 半径的直径是 48 pt")
            XCTAssertEqual(landedDiameter, 48, accuracy: 0.5,
                           "\(label): 落点后的直径也是 48 pt")
        }
    }

    // MARK: - 3. keystone keeps the scale (shape only)

    func testKeystoneKeepsTheScale() throws {
        let (loupe, session) = try makeLoupe()
        session.healTool = true
        session.selectedHealSpotID = nil

        // 100 % actual: the short edge in view points is 500 in **both** projections, so the only
        // difference between the two measurements is the keystone. A 0.4 short-edge radius makes the
        // ellipse well clear of the 1.25-texel containment halo (a 24 pt preset at 100 % would be
        // almost circular at the frame centre).
        setZoom(loupe, 1.0)
        session.applyEdit { $0.healSpots = [] }
        session.selectedHealSpotID = nil
        let landed = try XCTUnwrap(loupe.addHealSpot(atViewPoint: centre(loupe)))
        session.setHealRadius(0.4, for: landed.id, commitSearch: false, commit: false)
        session.selectedHealSpotID = landed.id

        loupe.pointerMoved(to: centre(loupe))
        loupe.refreshHealRing()
        let ortho = loupe.canvasView.brushRing.ringPolygon
        let orthoDiameter = try XCTUnwrap(loupe.healRingDiameter)
        let orthoAxes = radialAxes(ortho)
        let orthoArea = polygonArea(ortho)
        let orthoShort = try shortEdgePoints(session)

        // Keystone 0.15 at the same 100 % — the circle's image is an ellipse.
        setKeystone(session)
        setZoom(loupe, 1.0)
        loupe.pointerMoved(to: centre(loupe))
        loupe.refreshHealRing()
        let warped = loupe.canvasView.brushRing.ringPolygon
        let warpedDiameter = try XCTUnwrap(loupe.healRingDiameter)
        let warpedAxes = radialAxes(warped)
        let warpedArea = polygonArea(warped)
        let warpedShort = try shortEdgePoints(session)

        let ratio = warpedAxes.ratio

        print(String(format: "HEAL613 T3 orthoD=%.4f orthoMajor=%.4f orthoArea=%.1f shortPts=%.1f "
                     + "warpedD=%.4f warpedMajor=%.4f warpedMinor=%.4f ratio=%.4f warpedArea=%.1f shortPts=%.1f",
                     orthoDiameter, orthoAxes.major, orthoArea, orthoShort,
                     warpedDiameter, warpedAxes.major, warpedAxes.minor, ratio, warpedArea, warpedShort))

        // The projection's short edge (the scale base) does not move under a keystone.
        XCTAssertEqual(warpedShort, orthoShort, accuracy: 0.5,
                       "keystone 只改形状，不改短边基准")
        // The **scale base** does not move: only the shape changes.
        XCTAssertEqual(warpedDiameter, orthoDiameter, accuracy: 0.5,
                       "keystone 只改形状，不改标称直径")
        XCTAssertEqual(warpedDiameter, 2 * 0.4 * warpedShort, accuracy: 0.5,
                       "标称直径仍是 2 × fraction × shortEdgePoints")
        // It is an ellipse whose longest axis is the major diameter.
        XCTAssertGreaterThan(ratio, 1.05, "keystone 0.15 下必须成椭圆")
        XCTAssertGreaterThan(warpedAxes.major, warpedDiameter,
                             "长轴必须大于标称直径")
        XCTAssertLessThan(warpedAxes.minor, warpedDiameter,
                          "短轴必须小于标称直径")
        // Area is preserved: the warp redistributes the disk, it does not add a constant.
        XCTAssertEqual(warpedArea, orthoArea, accuracy: 0.10 * orthoArea,
                       "keystone 下面积必须与 orthographic 档一致（±10%）")
        // The report's formula: major axis = nominal diameter × (1 + (ellipse ratio − 1) / 2),
        // i.e. the nominal diameter is the geometric mean of the two axes.
        let formula = warpedDiameter * (1 + (ratio - 1) / 2)
        XCTAssertEqual(warpedAxes.major, formula, accuracy: 0.04 * warpedDiameter,
                       "长轴必须等于 2·r·shortEdgePoints × (1 + 椭圆比−1)/2")
        XCTAssertEqual(warpedDiameter,
                       (warpedAxes.major * warpedAxes.minor).squareRoot(),
                       accuracy: 0.04 * warpedDiameter,
                       "标称直径必须是长短轴的几何平均（面积一致）")
    }

    // MARK: - 4. reverse gate: the old bbox-diagonal reading makes cases 1 & 2 red

    func testTheRingDiameterReverseGate() throws {
        let (loupe, session) = try makeLoupe()
        session.healTool = true
        session.selectedHealSpotID = nil

        // A **fixed** document fraction, so the halo's share is the same at every zoom (the report's
        // 0.048 in its 1600×1000 fixture). A fixed screen preset would change the fraction with zoom.
        setZoom(loupe, 1.0)
        session.applyEdit { $0.healSpots = [] }
        session.selectedHealSpotID = nil
        let spot = try XCTUnwrap(loupe.addHealSpot(atViewPoint: centre(loupe)))
        session.setHealRadius(0.048, for: spot.id, commitSearch: false, commit: false)
        session.selectedHealSpotID = spot.id

        for (label, zoom) in [("fit", nil), ("100%", 1.0), ("400%", 4.0)] as [(String, Double?)] {
            setZoom(loupe, zoom)
            loupe.pointerMoved(to: centre(loupe))
            loupe.refreshHealRing()
            let nominal = try XCTUnwrap(loupe.healRingDiameter)

            HealRingScale613.reportsBoundingBoxDiagonal = true
            loupe.refreshHealRing()
            let old = try XCTUnwrap(loupe.healRingDiameter)
            HealRingScale613.reportsBoundingBoxDiagonal = false
            loupe.refreshHealRing()

            let factor = old / nominal
            print(String(format: "GATE613 %@ nominal=%.4f oldDiagonal=%.4f factor=%.5f",
                         label, nominal, old, factor))
            // √2 (bbox diagonal vs diameter) × (1 + 1.25 / (0.048 × 1000)) = 1.4510 at every zoom.
            XCTAssertEqual(factor, 1.4510, accuracy: 0.01,
                           "\(label): 旧的对角线读数必须在三档都大 1.4510 倍")
            XCTAssertGreaterThan(abs(old - nominal), 0.5,
                                 "\(label): 反向门必须让验收第 1/2 条变红")
        }
    }

    // MARK: - 5. the two short edges really are one number

    func testTheTwoShortEdgesAreTheSame() throws {
        let (loupe, session) = try makeLoupe()
        session.healTool = true

        for (label, zoom) in [("fit", nil), ("100%", 1.0), ("400%", 4.0)] as [(String, Double?)] {
            setZoom(loupe, zoom)
            let framing = try XCTUnwrap(loupe.framing())
            let mapping = framing.mapping(of: loupe.viewState)
            let frameShort = min(mapping.frameWidth, mapping.frameHeight)
            let shortEdgePoints = try shortEdgePoints(session)
            let mappingPoints = frameShort * mapping.canvasPerSource / loupe.backingScale
            let transform = try XCTUnwrap(mapping.transform)
            let transformSourceShort = Double(min(transform.source.width, transform.source.height))
            let map = try XCTUnwrap(loupe.healSourceMapping())

            print(String(format: "HEAL613 T5 %@ frameShortPx=%.3f shortEdgePoints=%.4f "
                         + "mappingPoints=%.4f transformSourceShortPx=%.3f ringShortPx=%.3f",
                         label, frameShort, shortEdgePoints, mappingPoints,
                         transformSourceShort, map.sourceShortEdgePixels))
            XCTAssertEqual(mappingPoints, shortEdgePoints, accuracy: 1e-9,
                           "\(label): frameWidth/frameHeight × canvasPerSource / backing 必须就是卡片短边")
            XCTAssertEqual(transformSourceShort, frameShort, accuracy: 1e-9,
                           "\(label): 两个短边来源本来就是同一个数（所以 1.4510 不是短边差）")
            XCTAssertEqual(map.sourceShortEdgePixels, frameShort, accuracy: 1e-9,
                           "\(label): 环的短边必须来自 mapping，不是 transform.source 的另一套")
        }
    }
}
