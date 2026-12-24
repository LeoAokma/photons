import XCTest
import StoreKit
import StoreKitTest
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import CryptoKit
import UIKit
import Metal
import os
import PhotonsWorkspaceUI
import PhotonsLocalization
import PhotonsCore
import PhotonsExport
import PhotonsCatalog
import PhotonsPanorama
@testable import PhotonsMobile
@testable import PhotonsExtensions

final class IPadEngineTests: XCTestCase {
    func testFilmHistogramsStayOutsideScrollingControlsAcrossWindowSizes() throws {
        let short = MobileInspectorLayout(workspace: CGSize(width: 500, height: 400), film: .portra400)
        XCTAssertTrue(short.sideBySide)
        XCTAssertEqual(short.columnWidth, 210)
        XCTAssertEqual(short.bottomHeight, 244)
        for width: CGFloat in [320, 599, 600, 744, 949, 950, 1024] {
            let size = CGSize(width: width, height: 720)
            let film = MobileInspectorLayout(workspace: size, film: .rdpIII)
            let off = MobileInspectorLayout(workspace: size, film: nil)
            XCTAssertFalse(film.inlineHistogram)
            XCTAssertEqual(off.inlineHistogram, width < 600)
            XCTAssertEqual(film.bottomBar, width < 950)
            XCTAssertEqual(film.sideBySide, (600..<950).contains(width))
            if width < 600 {
                XCTAssertGreaterThanOrEqual(try XCTUnwrap(film.bottomHeight), 380)
                XCTAssertNil(film.columnWidth)
            } else if width < 950 {
                XCTAssertGreaterThanOrEqual(try XCTUnwrap(film.columnWidth), 244)
                XCTAssertGreaterThanOrEqual(width - (film.columnWidth ?? 0), 350)
                XCTAssertEqual(film.bottomHeight, off.bottomHeight)
            } else {
                XCTAssertNil(film.bottomHeight)
                XCTAssertNil(film.columnWidth)
            }
        }
    }

    @MainActor
    func testPhotonsSubscriptions() async throws {
        continueAfterFailure = false
        let url = try XCTUnwrap(Bundle(for: IPadEngineTests.self).url(forResource: "Photons", withExtension: "storekit"))
        let session = try SKTestSession(contentsOf: url)
        session.disableDialogs = true
        session.clearTransactions()
        defer { session.clearTransactions(); session.resetToDefaultState() }
        let service = PhotonsSubscriptions.shared
        service.start()
        let ids = PhotonsTier.offerings(for: .basic)
        let products = try await Product.products(for: ids)
        XCTAssertEqual(Set(products.map(\.id)), Set(ids))
        XCTAssertEqual(Set(products.compactMap { $0.subscription?.subscriptionGroupID }).count, 1)
        func expect(_ tier: PhotonsTier, line: UInt = #line) async throws {
            for _ in 0..<100 {
                if await service.refresh() == tier { return }
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTAssertEqual(service.tier, tier, line: line)
        }
        let basic = PhotonsTier.basic.productIDs[0], omni = PhotonsTier.omni.productIDs[0]
        try await expect(.preview)
        _ = try await session.buyProduct(identifier: basic)
        try await expect(.basic)
        try session.forceRenewalOfSubscription(productIdentifier: basic)
        try await expect(.basic)
        let upgraded = try await session.buyProduct(identifier: omni)
        try await expect(.omni)
        guard upgraded.environment == .xcode else { XCTFail("Missing Xcode session"); return }
        try await service.restore()
        try await expect(.omni)
        try session.refundTransaction(identifier: UInt(upgraded.id))
        try await expect(.preview)
        session.clearTransactions()
        // Run through a real simulated period boundary, including the interval between
        // cancelling auto-renewal and the end of the already purchased year.
        session.timeRate = .oneRenewalEveryTwoSeconds
        let annual = try await session.buyProduct(identifier: PhotonsTier.basic.productIDs[1])
        try session.disableAutoRenewForTransaction(identifier: UInt(annual.id))
        try await expect(.basic)
        try await expect(.preview)
    }

    @MainActor
    func testGuideSwipesRespectDirectionThresholdAndPageBounds() {
        let guide = GuidedTour(); guide.start([.init("one"),.init("two"),.init("three")])
        guide.swipe(translation: CGSize(width: 180,height: 0)); XCTAssertEqual(guide.index,0)
        guide.swipe(translation: CGSize(width: -30,height: 0)); XCTAssertEqual(guide.index,0)
        guide.swipe(translation: CGSize(width: -60,height: 80)); XCTAssertEqual(guide.index,0)
        guide.swipe(translation: CGSize(width: -180,height: 30)); XCTAssertEqual(guide.index,1)
        guide.swipe(translation: CGSize(width: -800,height: 0)); XCTAssertEqual(guide.index,2)
        guide.swipe(translation: CGSize(width: -180,height: 0)); XCTAssertEqual(guide.index,2)
        guide.swipe(translation: CGSize(width: 180,height: 20)); XCTAssertEqual(guide.index,1)
        guide.close(); guide.swipe(translation: CGSize(width: -180,height: 0)); XCTAssertFalse(guide.active)
    }
    func testInterfaceLanguageRespectsPreferenceAndDeviceOrder() {
        XCTAssertEqual(L10n.resolveLanguage(preference: nil,preferredLanguages: ["zh-Hans-US","en-US"]),"zh-Hans")
        XCTAssertEqual(L10n.resolveLanguage(preference: "system",preferredLanguages: ["fr-FR","zh-Hant-TW","en"]),"zh-Hans")
        XCTAssertEqual(L10n.resolveLanguage(preference: "system",preferredLanguages: ["en-GB","zh-Hans"]),"en")
        XCTAssertEqual(L10n.resolveLanguage(preference: "en",preferredLanguages: ["zh-Hans"]),"en")
        XCTAssertEqual(L10n.resolveLanguage(preference: "zh-Hans",preferredLanguages: ["en"]),"zh-Hans")
        XCTAssertEqual(L10n.resolveLanguage(preference: nil,preferredLanguages: ["fr","de"]),"en")
        XCTAssertEqual(L10n.resolveLanguage(preference: nil,preferredLanguages: []),"en")
    }
    func testQuickStartCompletionIsPerBuildAndSurvivesRelaunch() {
        let suite = "guide-test-\(UUID())", defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = MobileGuideHistory(defaults: defaults)
        XCTAssertFalse(first.hasSeen("0.1.0 (5)"))
        first.markSeen("0.1.0 (5)"); first.markSeen("0.1.0 (5)")
        let reopened = MobileGuideHistory(defaults: UserDefaults(suiteName: suite)!)
        XCTAssertTrue(reopened.hasSeen("0.1.0 (5)")); XCTAssertFalse(reopened.hasSeen("0.1.0 (6)"))
        reopened.markSeen("0.1.0 (6)")
        XCTAssertTrue(reopened.hasSeen("0.1.0 (5)"),"Returning to a previously seen build should not replay automatically")
        XCTAssertFalse(reopened.hasSeen("0.2.0 (5)"),"Marketing versions distinguish reused build numbers")
    }
    @MainActor
    func testGuideGeometryFallbackNavigationAndDismissal() {
        let guide = GuidedTour()
        let viewport = CGRect(x: 0,y: 40,width: 1000,height: 700)
        guide.register("toolbar",frame: CGRect(x: 0,y: 40,width: 1000,height: 58))
        guide.register("offscreen",frame: CGRect(x: 800,y: 900,width: 200,height: 80))
        var completions = 0
        guide.start([.init("one",target: "offscreen",fallback: "toolbar"),.init("two",target: "toolbar")]) { completions += 1 }
        XCTAssertEqual(guide.highlight(in: viewport),CGRect(x: 0,y: 0,width: 1000,height: 58))
        guide.previous(); XCTAssertEqual(guide.index,0)
        guide.next(); guide.next(); XCTAssertEqual(guide.index,1)
        let target = CGRect(x: 850,y: 20,width: 100,height: 50)
        let safe = CGRect(x: 16,y: 16,width: 968,height: 600)
        let card = TourLayout.cardArea(target: target,safe: safe)
        XCTAssertTrue(safe.contains(card)); XCTAssertFalse(card.intersects(target))
        guide.close(); guide.close(); XCTAssertFalse(guide.active); XCTAssertEqual(completions,1)
        XCTAssertEqual(TourLayout.cardArea(target: safe,safe: safe),safe)
    }

    func testDeghostToggleReusesRegisteredGeometry() async throws {
        let worker=engine(),urls=try MobileSamples.create(in:folder.appendingPathComponent("deghost"))
        let photos=urls.prefix(2).enumerated().map { MobilePhoto(id:"test-\($0.offset)",name:$0.element.lastPathComponent,url:$0.element,rating:0,width:768,height:512) }
        let plan=try await worker.analyze(photos,options:.init(),positions:[:],sensor:nil,cancellation:.init(),progress:{_,_ in})
        var options = plan.options
        XCTAssertFalse(options.avoidMotion)
        options.avoidMotion = true
        let on = try await worker.updatePanorama(plan, options: options, cancellation: .init())
        XCTAssertTrue(on.options.avoidMotion); XCTAssertEqual(on.origins, plan.origins)
        let off = try await worker.updatePanorama(on, options: plan.options, cancellation: .init())
        XCTAssertFalse(off.options.avoidMotion);XCTAssertEqual(off.origins,plan.origins);XCTAssertEqual(off.size,plan.size)
        XCTAssertNotNil(off.preview)
    }
    @MainActor
    func testCancelledRealignmentDoesNotAcceptAnOldPlan() async throws {
        let worker = engine()
        let urls = try MobileSamples.create(in: folder.appendingPathComponent("cancel-alignment"))
        let photos = urls.prefix(2).map { MobilePhoto(id: $0.lastPathComponent, name: $0.lastPathComponent,
            url: $0, rating: 0, width: 768, height: 512) }
        let original = try await worker.analyze(photos, options: .init(), positions: [:], sensor: nil,
            cancellation: .init(), progress: { _,_ in })
        let model = MobileWorkspaceModel(engine: worker)
        model.photos = photos
        model.selected = Set(photos.map(\.id))
        model.plan = original
        var accepted = false
        model.stitch(options: original.options, positions: [:], sensor: nil, registrationMode: .shift) { _ in
            accepted = true
        }
        model.cancel()
        for _ in 0..<400 where model.busy { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertFalse(model.busy)
        XCTAssertFalse(accepted)
        XCTAssertEqual(model.plan?.origins, original.origins)
    }

    private var folder: URL!
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ipad-test-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }
    private func engine() -> MobileEngine { MobileEngine(libraryURL: folder.appendingPathComponent("Test.photonslibrary")) }

    func testDetailSizingAccountsForSourceTextureAndMemory() throws {
        let request = MobileDetailRequest(rect: CGRect(x: 0.4,y: 0.4,width: 0.15,height: 0.15),scale: 1)
        let large = ImageSize(width: 11664,height: 8750)
        let bounded = try MobileDetailSizing.plan(source: large,output: large,request: request,
            textureLimit: 8192,availableBytes: 64 * 1024 * 1024 * 1024)
        XCTAssertLessThan(bounded.scale,1); XCTAssertLessThan(bounded.longEdge,8192)
        XCTAssertEqual(bounded.request.rect.minX,request.rect.minX,accuracy: 1e-12)
        XCTAssertEqual(bounded.request.rect.minY,request.rect.minY,accuracy: 1e-12)
        XCTAssertEqual(bounded.request.rect.width,request.rect.width,accuracy: 1e-12)
        XCTAssertEqual(bounded.request.rect.height,request.rect.height,accuracy: 1e-12)
        let ordinary = ImageSize(width: 4000,height: 3000)
        let native = try MobileDetailSizing.plan(source: ordinary,output: ordinary,request: request,
            textureLimit: 16384,availableBytes: 8 * 1024 * 1024 * 1024)
        XCTAssertEqual(native.scale,1,"Normal-size photos still receive real 1:1 detail")
        let constrained = try MobileDetailSizing.plan(source: ordinary,output: ordinary,request: request,
            textureLimit: 16384,availableBytes: 512 * 1024 * 1024)
        XCTAssertLessThan(constrained.scale,native.scale)
        XCTAssertThrowsError(try MobileDetailSizing.plan(source: large,output: large,request: request,
            textureLimit: 8192,availableBytes: 32 * 1024 * 1024))
        for bad in [MobileDetailRequest(rect: .zero,scale: 1),
                    MobileDetailRequest(rect: request.rect,scale: .nan),
                    MobileDetailRequest(rect: CGRect(x: 2,y: 2,width: 1,height: 1),scale: 1),
                    MobileDetailRequest(rect: CGRect(x: CGFloat.nan,y: 0,width: 1,height: 1),scale: 1)] {
            XCTAssertThrowsError(try MobileDetailSizing.plan(source: ordinary,output: ordinary,request: bad,
                textureLimit: 8192,availableBytes: 8 * 1024 * 1024 * 1024))
        }
    }

    func testBoundedDetailMatchesEditedPixelsAtItsDeclaredResolution() async throws {
        let engine = MobileEngine(libraryURL: folder.appendingPathComponent("Bounded.photonslibrary"),
                                  detailAvailableMemory: { 300 * 1024 * 1024 })
        let urls = try MobileSamples.create(in: folder.appendingPathComponent("bounded-pixels"))
        let photo = MobilePhoto(id: "bounded",name: "bounded",url: urls[0],rating: 0,width: 768,height: 512)
        var edit = EditModel.neutral
        edit.light.exposure = 0.6; edit.geometry.quarterTurns = 1
        edit.geometry.crop = .init(x: 0.125,y: 0.125,width: 0.75,height: 0.75)
        let request = MobileDetailRequest(rect: CGRect(x: 0.25,y: 0.25,width: 0.5,height: 0.5),scale: 1)
        let detail = try await engine.detail(photo,edit: edit,hdr: true,request: request)
        XCTAssertLessThan(detail.resolutionScale,1)
        let full = try await engine.frame(photo,edit: edit,hdr: true,edge: Int(768 * detail.resolutionScale))
        let crop = CGRect(x: Int((detail.rect.minX * Double(full.image.width)).rounded()),
                          y: Int((detail.rect.minY * Double(full.image.height)).rounded()),
                          width: detail.image.width,height: detail.image.height)
        let expected = try XCTUnwrap(full.image.cropping(to: crop))
        let actualData = try XCTUnwrap(detail.image.dataProvider?.data) as Data
        let expectedData = try XCTUnwrap(expected.dataProvider?.data) as Data
        // The padded halo is intentionally outside the viewport. Compare the visible
        // pixels, not the halo's own neighbourhood-clamped outer border.
        let x0 = max(0,Int(request.rect.minX * Double(full.image.width) - crop.minX))
        let y0 = max(0,Int(request.rect.minY * Double(full.image.height) - crop.minY))
        let x1 = min(detail.image.width,Int(request.rect.maxX * Double(full.image.width) - crop.minX))
        let y1 = min(detail.image.height,Int(request.rect.maxY * Double(full.image.height) - crop.minY))
        var delta = 0.0
        for y in y0..<y1 { for x in (x0 * 4)..<(x1 * 4) {
            let a = actualData.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: y * detail.image.bytesPerRow + x * 2,as: UInt16.self) }
            let b = expectedData.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: y * expected.bytesPerRow + x * 2,as: UInt16.self) }
            delta = max(delta,abs(Double(Float16(bitPattern: a)) - Double(Float16(bitPattern: b))))
        } }
        XCTAssertLessThan(delta,0.015,"Reduced-resolution details must preserve edits, crop, rotation and HDR pixels")
    }

    func testLowMemoryDetailDoesNotDecodeAndKeepsCachedPreview() async throws {
        let engine = MobileEngine(libraryURL: folder.appendingPathComponent("LowMemory.photonslibrary"),
                                  detailAvailableMemory: { 32 * 1024 * 1024 })
        let urls = try MobileSamples.create(in: folder.appendingPathComponent("low-memory"))
        let photo = MobilePhoto(id: "low",name: "low",url: urls[0],rating: 0,width: 768,height: 512)
        let preview = try await engine.frame(photo,edit: .neutral,hdr: true,edge: 320)
        let count = await engine.renderCount
        do {
            _ = try await engine.detail(photo,edit: .neutral,hdr: true,
                request: .init(rect: CGRect(x: 0.25,y: 0.25,width: 0.5,height: 0.5),scale: 1))
            XCTFail("Low memory should leave the existing preview in place")
        } catch { XCTAssertFalse(error.localizedDescription.isEmpty) }
        let after = await engine.renderCount; XCTAssertEqual(count,after)
        let retained = try await engine.frame(photo,edit: .neutral,hdr: true,edge: 320)
        XCTAssertTrue(retained.image === preview.image)
    }

    @MainActor
    func testOptionalLargeRAWZoomRendersBoundedDetailsAndReusesDecode() async throws {
        let input = FileManager.default.urls(for: .documentDirectory,in: .userDomainMask)[0]
            .appendingPathComponent("ValidationInputs/628-633/B0000628.3FR")
        guard FileManager.default.fileExists(atPath: input.path) else { throw XCTSkip("Optional local 100 MP RAW fixture") }
        let engine = engine(), size = try ImageSourceDecoder.size(at: input)
        let photo = MobilePhoto(id: "large-raw",name: input.lastPathComponent,url: input,rating: 0,width: size.width,height: size.height)
        let preview = try await engine.frame(photo,edit: .neutral,hdr: true,edge: 1200)
        let request = MobileDetailRequest(rect: CGRect(x: 0.4,y: 0.4,width: 0.15,height: 0.15),scale: 1)
        let detail = try await engine.detail(photo,edit: .neutral,hdr: true,request: request)
        XCTAssertGreaterThan(detail.image.width,Int(Double(preview.image.width) * request.rect.width))
        XCTAssertLessThan(detail.resolutionScale,1)
        XCTAssertGreaterThan(detail.resolutionScale,0.1)
        XCTAssertTrue(detail.rect.contains(request.rect))
        let before = await engine.renderCount
        let decodeScale = Float(Int(Double(max(size.width,size.height)) * detail.resolutionScale)) / Float(max(size.width,size.height))
        let decodes = RAWDecoder.decodeCounts()[decodeScale,default: 0]
        let sdr = try await engine.detail(photo,edit: .neutral,hdr: false,request: request)
        let again = try await engine.detail(photo,edit: .neutral,hdr: true,request: request)
        XCTAssertTrue(detail.image === again.image); XCTAssertEqual(sdr.rect,detail.rect)
        let after = await engine.renderCount; XCTAssertEqual(after,before)
        let moved = MobileDetailRequest(rect: CGRect(x: 0.45,y: 0.4,width: 0.15,height: 0.15),scale: 1)
        _ = try await engine.detail(photo,edit: .neutral,hdr: true,request: moved)
        // The host app may warm small thumbnails concurrently; only this detail rung
        // belongs to the full-detail decode whose reuse is being checked.
        XCTAssertEqual(RAWDecoder.decodeCounts()[decodeScale,default: 0],decodes,"Panning should reuse the bounded source decode")
        let model = MobileWorkspaceModel(engine: engine)
        model.hdr = true; model.active = photo; model.frame = preview
        model.requestDetail(request)
        for _ in 0..<300 where model.detailFrame == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNotNil(model.detailFrame)
        XCTAssertTrue(model.detailStatus.contains("50%"),model.detailStatus)
        XCTAssertNil(model.error); XCTAssertTrue(model.frame?.image === preview.image)
        model.requestDetail(nil)
        XCTAssertNil(model.detailFrame); XCTAssertTrue(model.detailStatus.isEmpty)
        print("100 MP RAW detail: scale \(detail.resolutionScale), patch \(detail.image.width) × \(detail.image.height), HDR/SDR and pan checked")
    }

    func testOptionalOversizedRAWThrowsBeforeMetalAllocation() throws {
        let input = FileManager.default.urls(for: .documentDirectory,in: .userDomainMask)[0]
            .appendingPathComponent("ValidationInputs/628-633/B0000628.3FR")
        guard FileManager.default.fileExists(atPath: input.path) else { throw XCTSkip("Optional local 100 MP RAW fixture") }
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let size = try ImageSourceDecoder.size(at: input)
        guard max(size.width,size.height) > MetalTextureLimits.maximum2DDimension(for: device) else {
            throw XCTSkip("This device supports the original source dimensions")
        }
        XCTAssertThrowsError(try RAWDecoder().decodeDetailed(input)) { error in
            guard let dimensions = error as? TextureDimensionError else { return XCTFail("Unexpected error: \(error)") }
            XCTAssertGreaterThan(max(dimensions.width,dimensions.height),dimensions.maximum)
            print("RAW descriptor safely rejected: \(dimensions.width) × \(dimensions.height), limit \(dimensions.maximum)")
        }
    }

    func testLensProfileDetailsPreserveCaptureMetadataAndCoverage() async throws {
        let engine = engine(), profiles = try await engine.profiles()
        let summary = try XCTUnwrap(profiles.first { $0.id == LCCLensProfile.builtInID })
        let profile = try await engine.profile(summary.id)
        try profile.validate()
        XCTAssertEqual(summary.captureCount,profile.captures.count)
        let stored = try LCCProfileCodec.decode(Data(contentsOf: LCCProfileStore().url(for: summary.id)))
        XCTAssertEqual(profile.notes, stored.notes)
        XCTAssertEqual(summary.name, profile.name)
        XCTAssertEqual(summary.camera, profile.camera)
        XCTAssertNotNil(LCCProfileSummary(profile).calibrationBody)
        for orientation in profile.orientations {
            let captures = profile.captures(for: orientation), bounds = MobileProfileCoverage.bounds(profile.captures(for: orientation))
            XCTAssertFalse(bounds.isNull)
            for capture in captures { XCTAssertTrue(bounds.contains(capture.fieldRect)); XCTAssertGreaterThan(capture.grid.width,1); XCTAssertGreaterThan(capture.pixelWidth,0) }
        }
    }

    func testDiskPreviewBudgetTracksOverwriteRecencyRestartAndExternalChanges() throws {
        let directory = folder.appendingPathComponent("MobilePreviews")
        let a = directory.appendingPathComponent("a.pair")
        let b = directory.appendingPathComponent("b.pair")
        let c = directory.appendingPathComponent("c.pair")
        var cache = MobilePreviewDiskCache(budget: 10)
        try cache.write(Data(count: 3), to: a)
        try cache.write(Data(count: 4), to: b)
        try cache.write(Data(count: 5), to: a)
        XCTAssertEqual(cache.bytes, 9)
        cache.touch(a, at: Date(timeIntervalSinceNow: 60))
        try cache.write(Data(count: 4), to: c)
        XCTAssertEqual(cache.scans, 1)
        XCTAssertEqual(cache.bytes, 9)
        XCTAssertFalse(FileManager.default.fileExists(atPath: b.path))
        var restarted = MobilePreviewDiskCache(budget: 10)
        try restarted.write(Data(count: 4), to: b)
        XCTAssertFalse(FileManager.default.fileExists(atPath: c.path))
        XCTAssertEqual(restarted.bytes, 9)
        try FileManager.default.removeItem(at: directory)
        try restarted.write(Data(count: 6), to: c)
        XCTAssertEqual(restarted.bytes, 6)
        XCTAssertEqual(restarted.scans, 2)
        try restarted.write(Data(count: 11), to: a)
        XCTAssertEqual(restarted.bytes, 0)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    func testClearCacheKeepsLibraryOriginalsEditsFoldersAndProfiles() async throws {
        let engine = engine(), urls = try MobileSamples.create(in: folder.appendingPathComponent("clear-cache"))
        let group = try await engine.createFolder("Keep")
        _ = try await engine.importPhotos(urls,skipDuplicates: true,folder: group.id,progress: { _,_ in })
        let photos = try await engine.photos(), photo = try XCTUnwrap(photos.first)
        let original = try Data(contentsOf: photo.url)
        var edit = EditModel.neutral; edit.light.exposure = 0.8
        try await engine.save(edit,history: .init(baseline: edit),id: photo.id)
        let profiles = try await engine.profiles()
        let export = folder.appendingPathComponent("Test.photonslibrary/Exports/keep.txt")
        try FileManager.default.createDirectory(at: export.deletingLastPathComponent(),withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: export)
        _ = try await engine.frame(photo,edit: edit,hdr: true)
        let before = try await engine.cacheUsage(); XCTAssertGreaterThan(before.diskBytes,0); XCTAssertGreaterThan(before.memoryBytes,0)
        try await engine.clearPreviewCache()
        let after = try await engine.cacheUsage(); XCTAssertEqual(after.diskBytes,0); XCTAssertEqual(after.memoryBytes,0); XCTAssertEqual(after.files,0)
        XCTAssertEqual(try Data(contentsOf: photo.url),original); XCTAssertEqual(try Data(contentsOf: export),Data("keep".utf8))
        let stored = try await engine.edit(photo.id), folders = try await engine.folderIndex(), remainingProfiles = try await engine.profiles()
        XCTAssertEqual(stored.light.exposure,0.8); XCTAssertEqual(folders.assignments[photo.id],group.id); XCTAssertEqual(profiles,remainingProfiles)
        let count = await engine.renderCount
        _ = try await engine.frame(photo,edit: edit,hdr: true)
        let regenerated = await engine.renderCount; XCTAssertEqual(regenerated,count+1)
    }

    func testPairedPreviewCacheSurvivesToggleRestartAndInvalidatesEdits() async throws {
        let engine = engine(), urls = try MobileSamples.create(in: folder.appendingPathComponent("cache"))
        let photo = MobilePhoto(id: "cache",name: "cache",url: urls[0],rating: 0,width: 768,height: 512)
        var edit = EditModel.neutral; edit.light.exposure = 2
        let hdr = try await engine.frame(photo,edit: edit,hdr: true)
        let count = await engine.renderCount
        let sdr = try await engine.frame(photo,edit: edit,hdr: false)
        let again = try await engine.frame(photo,edit: edit,hdr: true)
        let afterToggle = await engine.renderCount
        XCTAssertEqual(count,afterToggle); XCTAssertTrue(again.image === hdr.image)
        XCTAssertNotEqual(hdr.histogram?.binsDigest(),sdr.histogram?.binsDigest())
        for i in 0..<8 { var e = edit; e.light.exposure = Double(i)/10; _ = try await engine.frame(photo,edit: e,hdr: false,edge: 320) }
        let afterWarming = await engine.renderCount
        _ = try await engine.frame(photo,edit: edit,hdr: false)
        let afterFull = await engine.renderCount; XCTAssertEqual(afterWarming,afterFull)
        let reopened = self.engine()
        let disk = try await reopened.frame(photo,edit: edit,hdr: true)
        let diskCount = await reopened.renderCount
        XCTAssertEqual(diskCount,0); XCTAssertEqual(disk.histogram,hdr.histogram)
        XCTAssertEqual(disk.image.dataProvider?.data,hdr.image.dataProvider?.data)
        edit.light.exposure = 2.5
        _ = try await reopened.frame(photo,edit: edit,hdr: false)
        let editedCount = await reopened.renderCount; XCTAssertEqual(editedCount,1)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 10)],ofItemAtPath: photo.url.path)
        _ = try await reopened.frame(photo,edit: edit,hdr: true)
        let replacedCount = await reopened.renderCount; XCTAssertEqual(replacedCount,2)
        let request = MobileDetailRequest(rect: CGRect(x: 0.2,y: 0.2,width: 0.4,height: 0.4),scale: 1)
        let detail = try await reopened.detail(photo,edit: edit,hdr: true,request: request)
        let beforeDetailToggle = await reopened.renderCount
        let detailSDR = try await reopened.detail(photo,edit: edit,hdr: false,request: request)
        let afterDetailToggle = await reopened.renderCount
        XCTAssertEqual(beforeDetailToggle,afterDetailToggle); XCTAssertEqual(detail.rect,detailSDR.rect)
        var memory = MobilePreviewMemoryCache(budget: 2*(hdr.image.bytesPerRow*hdr.image.height+sdr.image.bytesPerRow*sdr.image.height))
        let pair = MobilePreviewPair(hdr: hdr,sdr: sdr)
        memory.put(pair,key: "a"); memory.put(pair,key: "b"); _ = memory.get("a"); memory.put(pair,key: "c")
        XCTAssertNil(memory.get("b")); XCTAssertNotNil(memory.get("a")); XCTAssertLessThanOrEqual(memory.bytes,memory.budget)
        let directory = folder.appendingPathComponent("Test.photonslibrary/MobilePreviews")
        for url in try FileManager.default.contentsOfDirectory(at: directory,includingPropertiesForKeys: nil) { try Data("broken".utf8).write(to: url) }
        let corruptReader = self.engine()
        _ = try await corruptReader.frame(photo,edit: edit,hdr: false)
        let fallbackCount = await corruptReader.renderCount; XCTAssertEqual(fallbackCount,1)
    }

    func testLegacyPreviewIsRegeneratedAfterEngineUpgrade() async throws {
        let producer = engine(), urls = try MobileSamples.create(in: folder.appendingPathComponent("upgrade"))
        let photo = MobilePhoto(id: "upgrade",name: "upgrade",url: urls[0],rating: 0,width: 768,height: 512)
        let edit = EditModel.neutral
        _ = try await producer.frame(photo,edit: edit,hdr: true)
        let directory = folder.appendingPathComponent("Test.photonslibrary/MobilePreviews")
        let records = try FileManager.default.contentsOfDirectory(at: directory,includingPropertiesForKeys: nil)
        XCTAssertEqual(records.count,1)
        let record = try XCTUnwrap(records.first)
        // Re-create the actual pre-upgrade disk filename, with a valid pair payload. An app
        // upgrade must miss this entry rather than accept obsolete but decodable pixels.
        let attributes = try FileManager.default.attributesOfItem(atPath: photo.url.path)
        let source = "\(photo.url.path):\((attributes[.size] as? NSNumber)?.int64Value ?? 0):\((attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let legacy = SHA256.hash(data: Data("ipad-v3-pair:\(photo.id):\(source):1600:".utf8) + (try encoder.encode(edit)))
            .map { String(format: "%02x",$0) }.joined()
        let oldURL = directory.appendingPathComponent(legacy + ".pair")
        try FileManager.default.moveItem(at: record,to: oldURL)
        let upgraded = engine()
        _ = try await upgraded.frame(photo,edit: edit,hdr: false)
        let renders = await upgraded.renderCount
        XCTAssertEqual(renders,1,"An old algorithm's preview must be regenerated")
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldURL.path),"Disposable old entries remain under normal size pruning")
        let reopened = engine()
        _ = try await reopened.frame(photo,edit: edit,hdr: true)
        let reused = await reopened.renderCount
        XCTAssertEqual(reused,0,"Current-generation pairs remain reusable across launches and HDR/SDR")
    }

    func testPanoramaDisplayModeReusesCompositePreview() async throws {
        let engine = engine(), urls = try MobileSamples.create(in: folder.appendingPathComponent("pano-cache"))
        let photos = urls.map { MobilePhoto(id: $0.lastPathComponent,name: $0.lastPathComponent,url: $0,rating: 0,width: 768,height: 512) }
        let plan = try await engine.analyze(photos,options: .init(),positions: [:],sensor: nil,cancellation: .init(),progress: { _,_ in })
        let first = try await engine.frame(plan,hdr: true)
        _ = try await engine.frame(plan,hdr: false)
        let again = try await engine.frame(plan,hdr: true)
        let count = await engine.panoramaPreviewCount
        XCTAssertEqual(count,1); XCTAssertTrue(first.image === again.image)
    }

    @MainActor
    func testPanoramaCropRefreshesDisplayAndSurvivesToneAndSeamUpdates() async throws {
        let engine = engine(), urls = try MobileSamples.create(in: folder.appendingPathComponent("pano-crop"))
        let photos = urls.map { MobilePhoto(id: $0.lastPathComponent,name: $0.lastPathComponent,url: $0,rating: 0,width: 768,height: 512) }
        var options = PanoramaOptions(); options.avoidMotion = false
        var plan = try await engine.analyze(photos,options: options,positions: [:],sensor: nil,cancellation: .init(),progress: { _,_ in })
        // Leave an unambiguous uncovered strip at the bottom of the canvas.
        plan.warps = plan.origins.map { PanoramaTransform.translation($0).multiplied(by: .scale(1, 0.75)) }
        plan = try await engine.updatePanorama(plan,options: options,cancellation: .init())
        let target = plan.outputSize(cropUncovered: true)
        XCTAssertLessThan(target.height, plan.outputSize.height)
        let model = MobileWorkspaceModel(engine: engine)
        model.beginPanorama()
        model.hdr = true
        model.plan = plan
        let full = try await engine.frame(plan,hdr: true)
        model.frame = full
        func waitForPreview() async throws {
            for _ in 0..<400 where model.rendering || model.busy { try await Task.sleep(for: .milliseconds(25)) }
            XCTAssertFalse(model.rendering || model.busy)
            XCTAssertNil(model.error)
        }
        model.setPanoramaCrop(true)
        try await waitForPreview()
        let cropped = try XCTUnwrap(model.frame)
        XCTAssertLessThan(cropped.image.height,full.image.height)
        XCTAssertEqual(cropped.fullSize?.height,Int(target.height))
        XCTAssertEqual(model.canvasSize,target)
        XCTAssertNotEqual(cropped.histogram?.binsDigest(),full.histogram?.binsDigest())
        let sdr = try await engine.frame(plan,hdr: false,cropUncovered: true)
        XCTAssertEqual(sdr.fullSize,cropped.fullSize)
        let count = await engine.panoramaPreviewCount
        XCTAssertEqual(count,2,"Each crop has one shared HDR/SDR preview pair")
        model.setPanoramaTone(.init(exposureEV: 1,highlightHeadroom: 2))
        try await waitForPreview()
        XCTAssertEqual(model.frame?.fullSize,cropped.fullSize)
        options.matchExposure.toggle()
        model.updatePanoramaOptions(options)
        try await waitForPreview()
        XCTAssertEqual(model.frame?.fullSize,cropped.fullSize)
        model.setPanoramaCrop(false)
        try await waitForPreview()
        XCTAssertEqual(model.frame?.fullSize,full.fullSize)
        model.setPanoramaCrop(true)
        model.endPanorama()
        XCTAssertFalse(model.cropUncovered)
        XCTAssertNil(model.plan)
    }

    func testHistogramAdditiveBandsAndPixelCoverageKeepNeutralPeaks() {
        let bands = MobileHistogramReading.bands(tops: [20,40,60],bottom: 100)
        XCTAssertEqual(bands.map(\.mask),[7,3,1]) // white, yellow, red; no channel exceeds 1.
        XCTAssertEqual(bands.map(\.height),[40,20,20])
        let neutral = MobileHistogramReading.bands(tops: [25,25,25],bottom: 100).filter { $0.height > 0 }
        XCTAssertEqual(neutral.count,1); XCTAssertEqual(neutral.first?.mask,7)
        let points = [CGPoint(x: 0,y: 100),CGPoint(x: 0.5,y: 10),CGPoint(x: 1,y: 100)]
        var cursor = 0
        XCTAssertEqual(MobileHistogramReading.top(points,from: 0.2,to: 0.8,cursor: &cursor),10)
        XCTAssertEqual(MobileHistogramReading.top(points,from: 0.8,to: 1,cursor: &cursor),64,accuracy: 0.0001)
        XCTAssertTrue(MobileHistogramReading.bin(at: 0.75).tail,"HDR/SDR use the same fixed axis")
    }

    func testHistogramAxisAndDisplayClippingMatchMacSemantics() throws {
        XCTAssertEqual(MobileHistogramReading.bin(at: 0.25).index,128)
        XCTAssertTrue(MobileHistogramReading.bin(at: 0.5).tail)
        XCTAssertEqual(MobileHistogramReading.bin(at: 0.75).index,128)
        XCTAssertEqual(MobileHistogramReading.bin(at: 1).index,255)
        let sample = LinearSample(width: 3,height: 1,rgba: [0,0,0,1, 1,1,1,1, 4,4,4,1])
        let histogram = HistogramSnapshot(sample: sample,canvas: ImageSize(width: 300,height: 100)).hdr
        XCTAssertEqual(histogram.luma.clippedLow,1.0/3,accuracy: 0.001)
        XCTAssertGreaterThan(histogram.withDisplayHeadroom(1).luma.clippedCeiling,histogram.withDisplayHeadroom(8).luma.clippedCeiling)
        XCTAssertEqual(histogram.withDisplayHeadroom(1).binsDigest(),histogram.withDisplayHeadroom(8).binsDigest())
        XCTAssertEqual(MobileHistogramReading.percent(0.0001),"<0.1%")
    }

    @MainActor
    func testLibraryShowsEveryManagedPhotoBeyondFirstTwoHundred() async throws {
        let source = folder.appendingPathComponent("large-import")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2))
        for index in 0..<205 {
            let png = renderer.pngData { context in
                UIColor(red: CGFloat(index)/255, green: 0, blue: 0, alpha: 1).setFill()
                context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
            }
            try png.write(to: source.appendingPathComponent("Frame-\(index).png"))
        }
        let worker = engine()
        let summary = try await worker.importPhotos([source], skipDuplicates: false, progress: { _,_ in })
        XCTAssertEqual(summary.added, 205)
        try FileManager.default.removeItem(at: source)
        let reopened = self.engine()
        let photos = try await reopened.photos()
        XCTAssertEqual(photos.count, 205)
        XCTAssertEqual(Set(photos.map(\.id)), Set(summary.addedAssetIDs))
        XCTAssertTrue(photos.allSatisfy { FileManager.default.isReadableFile(atPath: $0.url.path) })
        XCTAssertEqual(photos.first?.name, "Frame-0.png")
        XCTAssertEqual(photos.last?.name, "Frame-204.png")
    }

    func testFolderImportAssignsOnlyNewIDsAndLeavesDuplicatesInPlace() async throws {
        let worker = engine()
        let urls = try MobileSamples.create(in: folder.appendingPathComponent("mixed-import"))
        let a = try await worker.createFolder("First")
        let b = try await worker.createFolder("Second")
        let first = try await worker.importPhotos([urls[0]], skipDuplicates: true, folder: a.id, progress: { _,_ in })
        let mixed = try await worker.importPhotos(urls, skipDuplicates: true, folder: b.id, progress: { _,_ in })
        let copy = try await worker.importPhotos([urls[0]], skipDuplicates: false, folder: b.id, progress: { _,_ in })
        let duplicate = try await worker.importPhotos(urls, skipDuplicates: true, folder: a.id, progress: { _,_ in })
        XCTAssertEqual(mixed.addedAssetIDs.count, 2)
        XCTAssertEqual(copy.addedAssetIDs.count, 1)
        XCTAssertTrue(duplicate.addedAssetIDs.isEmpty)
        let index = try await self.engine().folderIndex()
        XCTAssertEqual(index.assignments.count, 4)
        XCTAssertEqual(index.assignments[try XCTUnwrap(first.addedAssetIDs.first)], a.id)
        for id in mixed.addedAssetIDs + copy.addedAssetIDs {
            XCTAssertEqual(index.assignments[id], b.id)
        }
    }

    func testSingleLibraryFoldersPersistWithoutChangingOriginalsOrEdits() async throws {
        let engine = engine(), urls = try MobileSamples.create(in: folder.appendingPathComponent("folder-samples"))
        let first = try await engine.createFolder("Travel"), second = try await engine.createFolder("Studio")
        _ = try await engine.importPhotos(urls,skipDuplicates: true,folder: first.id,progress: { _,_ in })
        let photos = try await engine.photos(), photo = try XCTUnwrap(photos.first)
        let original = try Data(contentsOf: photo.url)
        var edit = EditModel.neutral; edit.light.exposure = 0.7
        try await engine.save(edit,history: .init(baseline: edit),id: photo.id)
        try await engine.movePhotos([photo.id],to: second.id)
        try await engine.renameFolder(second.id,to: "Portraits")
        let reopened = self.engine(), index = try await reopened.folderIndex()
        XCTAssertEqual(index.assignments[photo.id],second.id)
        XCTAssertEqual(index.folders.first { $0.id == second.id }?.name,"Portraits")
        XCTAssertEqual(index.assignments.count,3)
        try await reopened.removeFolder(second.id)
        let removed = try await reopened.folderIndex(), saved = try await reopened.edit(photo.id)
        XCTAssertNil(removed.assignments[photo.id]); XCTAssertEqual(saved.light.exposure,0.7)
        XCTAssertEqual(try Data(contentsOf: photo.url),original)
        do { _ = try await engine.createFolder(" travel "); XCTFail("Duplicate names must be rejected") } catch { }
        do { _ = try await engine.importPhotos([folder.appendingPathComponent("Other.photonslibrary")],skipDuplicates: true,progress: { _,_ in }); XCTFail("Must not import another library") } catch { }
        let remaining = try await reopened.photos(); XCTAssertEqual(remaining.count,3)
    }

    func testAutoColorReMeasuresTheEditedPhotoAndLeavesToneAlone() async throws {
        let worker = engine(), urls = try MobileSamples.create(in: folder.appendingPathComponent("auto-color"))
        let photo = MobilePhoto(id: "color", name: "test", url: urls[0], rating: 0, width: 768, height: 512)
        var source = EditModel.neutral
        source.color.saturation = -85
        source.light.exposure = -0.25
        let edited = try await worker.autoColor(photo, edit: source)
        XCTAssertEqual(edited.light, source.light)
        XCTAssertTrue(edited.color.saturation > source.color.saturation || edited.color.vibrance > source.color.vibrance)
        source.color.saturation = 70; source.color.vibrance = 90
        let fromHigh = try await worker.autoColor(photo, edit: source)
        XCTAssertEqual(fromHigh, edited)
        let again = try await worker.autoColor(photo, edit: edited)
        XCTAssertEqual(again, edited)
    }

    func testAutoLightMeasuresThePhotoAndPreservesOtherAdjustments() async throws {
        let worker = engine(), urls = try MobileSamples.create(in: folder.appendingPathComponent("auto-light"))
        let photo = MobilePhoto(id: "light", name: "test", url: urls[0], rating: 0, width: 768, height: 512)
        var edit = EditModel.neutral
        edit.light.exposure = -3
        edit.color.saturation = 7
        let result = try await worker.autoLight(photo, edit: edit)
        XCTAssertNotEqual(result.light, edit.light)
        XCTAssertEqual(result.color, edit.color)
        XCTAssertEqual(result.geometry, edit.geometry)
    }

    func testRAWControlDefaultsAndCapabilitiesSurvivePreviewCache() async throws {
        let worker = engine()
        let url = try makeFlat(name: "raw-controls.dng", exposure: 1)
        let photo = MobilePhoto(id: "raw", name: "raw", url: url, rating: 0, width: 320, height: 240)
        let reference = try RAWDecoder().decodeDetailed(url, options: .init(scale: 0.5))
        let fresh = try await worker.frame(photo, edit: .neutral, hdr: true, edge: 160)
        let reopened = engine()
        let cached = try await reopened.frame(photo, edit: .neutral, hdr: false, edge: 160)
        XCTAssertEqual(fresh.rawControls?.axes, reference.capabilities.detailAxes)
        XCTAssertEqual(fresh.rawControls?.baseline, reference.detailBaseline)
        XCTAssertEqual(cached.rawControls?.asShot, reference.asShotWhiteBalance)
        XCTAssertEqual(fresh.rawControls, cached.rawControls)
        let renders = await reopened.renderCount
        XCTAssertEqual(renders, 0)
    }

    func testDecoderPreferenceRefreshesCachedRAWAndKeepsMarkedProductsClassic() async throws {
        let previous = DecoderVersionPreference.setting
        defer { DecoderVersionPreference.setSetting(previous) }
        let worker = engine()
        let url = try makeFlat(name: "decoder-controls.dng", exposure: 1)
        let marked = url.deletingLastPathComponent().appendingPathComponent("decoder-controls-denoised.dng")
        try FileManager.default.copyItem(at: url, to: marked)
        let raw = MobilePhoto(id: "raw", name: "raw", url: url, rating: 0, width: 320, height: 240)
        let product = MobilePhoto(id: "product", name: "product", url: marked, rating: 0, width: 320, height: 240)
        for preference in [DecoderVersionPreference.Preference.preferV8, .preferV9] {
            DecoderVersionPreference.setSetting(preference)
            for photo in [raw, product] {
                let reference = try RAWDecoder().decodeDetailed(photo.url, options: .init(decoderVersionPreference: preference, scale: 0.5))
                let frame = try await worker.frame(photo, edit: .neutral, hdr: true, edge: 160)
                XCTAssertEqual(frame.rawControls?.effectiveVersion, reference.capabilities.effectiveVersion)
                XCTAssertFalse(photo.id == "product" && reference.capabilities.effectiveVersion.hasPrefix("9"))
            }
        }
        let count = await worker.renderCount
        XCTAssertEqual(count, 4)
    }

    func testIIQSensorOrderAndCameraRotationWithoutRAWDevelopment() throws {
        let url = folder.appendingPathComponent("Portrait.iIq")
        XCTAssertEqual(AssetKind.detect(url.pathExtension), .raw)
        for (turn, orientation) in [ImageOrientation.up, .right, .left, .down].enumerated() {
            // Deliberately only the bounded Phase One directory. No RAW pixels.
            var bytes = Data([73, 73, 42, 0])
            let words: [UInt32] = [0, 0x49494949, 0x52617743, 12, 3, 0,
                0x10d, 4, 4, 10652, 0x100, 4, 4, UInt32(turn), 0x10c, 4, 4, 14204]
            for word in words {
                var little = word.littleEndian
                withUnsafeBytes(of: &little) { bytes.append(contentsOf: $0) }
            }
            try bytes.write(to: url)
            let geometry = try XCTUnwrap(IIQGeometry.read(url))
            XCTAssertEqual(geometry.width, 14204)
            XCTAssertEqual(geometry.height, 10652)
            XCTAssertEqual(geometry.orientation(imageIO: 1), orientation)
            XCTAssertEqual(geometry.orientation(imageIO: 6), .right)
            XCTAssertEqual(RAWDecoder.sourceOrientation(of: url), orientation)
            XCTAssertTrue(ImageSourceDecoder.isRAW(url))
        }
    }

    @MainActor
    func testIIQRejectsJPEGAsRAWAndIgnoresOldPreviewPair() async throws {
        let url = folder.appendingPathComponent("Preview.IIQ")
        let jpeg = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 24)).jpegData(withCompressionQuality: 1) { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        }
        try jpeg.write(to: url)
        XCTAssertTrue(ImageSourceDecoder.isRAW(url))
        XCTAssertThrowsError(try ImageSourceDecoder.decodeRaster(url, scale: 1))
        XCTAssertThrowsError(try RAWDecoder.developmentFilter(for: url)) { error in
            XCTAssertEqual((error as NSError).domain, "Photons.IIQ")
        }
        XCTAssertThrowsError(try PanoramaSource(url: url))

        let photo = MobilePhoto(id: "legacy", name: url.lastPathComponent, url: url, rating: 0, width: 32, height: 24)
        let original = folder.appendingPathComponent("Preview.jpg")
        try jpeg.write(to: original)
        var raster = photo
        raster.url = original
        let worker = engine()
        _ = try await worker.frame(raster, edit: .neutral, hdr: false, edge: 320)
        let directory = folder.appendingPathComponent("Test.photonslibrary/MobilePreviews")
        let record = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let source = "\(url.path):\((attrs[.size] as? NSNumber)?.int64Value ?? 0):\((attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        let edit = EditModel.neutral
        let generation = "\(DecodeRecipe.current):\(StageAlgorithmVersion.graphVersion)" + edit.effects.postDenoiseKeyString
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let prefix = "ipad-v6-pair:\(DecodeRecipe.current):\(edit.decoderCachePreference):\(generation):\(photo.id):\(source):320:"
        let legacy = KeyBuilder.digest(ofBytes: Data(prefix.utf8) + (try encoder.encode(edit)))
        try FileManager.default.moveItem(at: record, to: directory.appendingPathComponent(legacy + ".pair"))
        do {
            _ = try await engine().frame(photo, edit: edit, hdr: false, edge: 320)
            XCTFail("A cached JPEG must not satisfy an IIQ development request")
        } catch {
            XCTAssertEqual((error as NSError).domain, "Photons.IIQ")
        }
    }

    func testOptionalFiveIQ4BayerDNGsRegisterAsPortraits() throws {
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ValidationInputs/IIQ")
        let urls = (1633...1637).map { directory.appendingPathComponent("P000\($0).dng") }
        guard urls.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else {
            throw XCTSkip("Optional five IQ4 Bayer DNGs with capture orientation")
        }
        let engine = PanoramaEngine()
        let plan = try engine.analyze(urls: urls)
        XCTAssertTrue(plan.isRegistered)
        XCTAssertEqual(plan.sources.count, 5)
        for source in plan.sources {
            XCTAssertEqual(source.orientation, 8)
            XCTAssertEqual(source.size, CGSize(width: 10652, height: 14204))
        }
        let preview = try XCTUnwrap(plan.preview)
        XCTAssertEqual(Double(preview.width) / Double(preview.height), 20996.0 / 14239.0, accuracy: 0.02)
        XCTAssertGreaterThan(plan.size.width, 19000)
        XCTAssertEqual(plan.size.height, 14204, accuracy: 300)
        print("Five portrait DNGs", plan.size, preview.width, preview.height)
    }

    func testOptionalIQ4PortraitRequiresNativeRAWBeforeStitching() throws {
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ValidationInputs/IIQ")
        let urls = (1633...1637).map { directory.appendingPathComponent("P000\($0).IIQ") }
        guard let first = urls.first, FileManager.default.fileExists(atPath: first.path) else {
            throw XCTSkip("Optional portrait IQ4 fixture P0001633.IIQ")
        }
        let meta = try MetadataReader.read(first)
        XCTAssertEqual(meta.width, 14204)
        XCTAssertEqual(meta.height, 10652)
        XCTAssertEqual(meta.orientation, 8)
        let source = try PanoramaSource(url: first)
        XCTAssertTrue(source.isRAW)
        XCTAssertEqual(source.orientation, 8)
        XCTAssertEqual(source.size, CGSize(width: 10652, height: 14204))
        XCTAssertEqual(source.sensor?.width, 40)
        XCTAssertEqual(source.sensor?.height, 53.4)
        let panorama = PanoramaEngine()
        do {
            let native = try RAWDecoder.developmentFilter(for: first)
            XCTAssertEqual(native?.orientation.rawValue, 8)
            XCTAssertEqual(native?.outputImage?.extent.size, source.size)
        } catch let error as NSError where error.domain == "Photons.IIQ" {
            XCTAssertThrowsError(try panorama.singlePhoto(source)) { error in
                XCTAssertEqual((error as NSError).domain, "Photons.IIQ")
            }
            throw XCTSkip("No full-resolution native IIQ decoder on this iPad. Metadata and rejection checked.")
        }
        let decoded = try RAWDecoder().decode(first, options: .init(scale: 0.125))
        XCTAssertGreaterThan(decoded.height, decoded.width)
        XCTAssertEqual(Double(decoded.width) / Double(decoded.height), 10652.0 / 14204, accuracy: 0.002)
        guard urls.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else {
            throw XCTSkip("Five portrait IQ4 files required for registration")
        }
        let plan = try panorama.analyze(urls: urls)
        XCTAssertTrue(plan.isRegistered)
        XCTAssertTrue(plan.sources.allSatisfy { $0.size == source.size && $0.orientation == 8 })
        XCTAssertGreaterThan(plan.size.width, 19000)
        XCTAssertEqual(plan.size.height, 14204, accuracy: 300)
    }

    func testPortraitRAWFitUsesUprightEditedDimensionsIncludingCachedPreviews() async throws {
        let worker = engine()
        for orientation in [1, 5, 6, 7, 8] {
            let url = try makeFlat(name: "fit-\(orientation).dng", exposure: 1, orientation: orientation)
            let photo = MobilePhoto(id: url.lastPathComponent, name: url.lastPathComponent, url: url,
                                    rating: 0, width: 320, height: 240)
            let upright = orientation == 1 ? ImageSize(width: 320, height: 240) : ImageSize(width: 240, height: 320)
            XCTAssertEqual(try ImageSourceDecoder.size(at: url), upright)
            var cropped = EditModel.neutral
            cropped.geometry.quarterTurns = 1
            cropped.geometry.crop = .init(x: 0, y: 0, width: 0.5, height: 1)
            for edit in [EditModel.neutral, cropped] {
                let expected = CropGeometry(geometry: edit.geometry, source: upright).canvas
                let fresh = try await worker.frame(photo, edit: edit, hdr: true, edge: 160)
                let reopened = engine()
                let cached = try await reopened.frame(photo, edit: edit, hdr: false, edge: 160)
                let renders = await reopened.renderCount
                XCTAssertEqual(renders, 0)
                for frame in [fresh, cached] {
                    XCTAssertEqual(frame.fullSize, expected)
                    XCTAssertEqual(frame.image.width * expected.height, frame.image.height * expected.width)
                    let full = try XCTUnwrap(frame.fullSize)
                    let view = CGSize(width: 794, height: 1090)
                    let fit = MobileZoomGeometry.fit(pixels: CGSize(width: full.width, height: full.height),
                                                    viewport: view, screenScale: 2)
                    let drawnWidth = CGFloat(frame.image.width) * min(CGFloat(full.width) / CGFloat(frame.image.width),
                        CGFloat(full.height) / CGFloat(frame.image.height)) * fit / 2
                    XCTAssertEqual(drawnWidth, min(view.width, view.height * CGFloat(frame.image.width) / CGFloat(frame.image.height)),
                                   accuracy: 1)
                }
            }
        }
    }

    func testZoomDetailMatchesEditedFullResolutionPixels() async throws {
        let engine = engine(), urls = try MobileSamples.create(in: folder.appendingPathComponent("detail-samples"))
        let photo = MobilePhoto(id: "detail",name: "detail",url: urls[0],rating: 0,width: 768,height: 512)
        var edit = EditModel.neutral
        edit.light.exposure = 0.6; edit.geometry.quarterTurns = 1
        edit.effects.nonBayerLuminanceNR = 50; edit.effects.nonBayerColorNR = 35
        edit.geometry.crop = .init(x: 0.125,y: 0.125,width: 0.75,height: 0.75)
        let full = try await engine.frame(photo,edit: edit,hdr: true,edge: 0)
        let request = MobileDetailRequest(rect: CGRect(x: 0.25,y: 0.25,width: 0.5,height: 0.5),scale: 1)
        let detail = try await engine.detail(photo,edit: edit,hdr: true,request: request)
        let rect = CGRect(x: detail.rect.minX*Double(full.image.width),y: detail.rect.minY*Double(full.image.height),width: Double(detail.image.width),height: Double(detail.image.height))
        let expected = try XCTUnwrap(full.image.cropping(to: rect))
        let actualData = try XCTUnwrap(detail.image.dataProvider?.data) as Data
        let expectedData = try XCTUnwrap(expected.dataProvider?.data) as Data
        var largest = 0.0
        let x0 = Int(request.rect.minX * Double(full.image.width) - rect.minX)
        let y0 = Int(request.rect.minY * Double(full.image.height) - rect.minY)
        let x1 = min(detail.image.width,Int(request.rect.maxX * Double(full.image.width) - rect.minX))
        let y1 = min(detail.image.height,Int(request.rect.maxY * Double(full.image.height) - rect.minY))
        for y in y0..<y1 {
            for x in (x0*4)..<(x1*4) {
                let a = actualData.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: y*detail.image.bytesPerRow+x*2,as: UInt16.self) }
                let b = expectedData.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: y*expected.bytesPerRow+x*2,as: UInt16.self) }
                largest = max(largest,abs(Double(Float16(bitPattern: a))-Double(Float16(bitPattern: b))))
            }
        }
        XCTAssertLessThan(largest,0.015,"Zoom must render the same edited pixels, including crop and rotation, not rescale the fit preview")
        XCTAssertLessThan(detail.image.width,full.image.width)
        XCTAssertEqual(MobileZoomGeometry.fit(pixels: CGSize(width: 4000,height: 3000),viewport: CGSize(width: 1000,height: 750),screenScale: 2),0.5)
        XCTAssertNil(MobileZoomGeometry.validPercent("nan")); XCTAssertNil(MobileZoomGeometry.validPercent("0"))
        XCTAssertEqual(MobileZoomGeometry.validPercent("150"),1.5)
    }

    @MainActor
    func testGlobalComparisonKeepsEditedGeometryAndResetsOnNavigationAndCacheClear() async throws {
        let worker = engine()
        let urls = try MobileSamples.create(in: folder.appendingPathComponent("comparison"))
        _ = try await worker.importPhotos(urls,skipDuplicates: true,progress: { _,_ in })
        let photos = try await worker.photos()
        let model = MobileWorkspaceModel(engine: worker)
        let first = try XCTUnwrap(photos.first)
        let second = try XCTUnwrap(photos.dropFirst().first)
        var edited = EditModel.neutral
        edited.geometry.quarterTurns = 1
        edited.geometry.crop = .init(x: 0.12,y: 0.18,width: 0.7,height: 0.6)
        edited.light.exposure = 1.5
        var neutral = EditModel.neutral
        neutral.geometry = edited.geometry
        let expected = try await worker.frame(first,edit: neutral,hdr: false)
        let current = try await worker.frame(first,edit: edited,hdr: false)
        model.active = first; model.showGrid = false; model.hdr = false
        model.edit = edited; model.frame = current
        let history = model.history
        func waitForRender() async throws {
            for _ in 0..<400 where model.rendering { try await Task.sleep(for: .milliseconds(25)) }
            XCTAssertFalse(model.rendering)
            XCTAssertNil(model.error)
        }
        func pixels(_ image: CGImage?) throws -> Data {
            try XCTUnwrap(image?.dataProvider?.data) as Data
        }
        model.toggleComparison()
        try await waitForRender()
        XCTAssertTrue(model.isComparing)
        XCTAssertEqual(try pixels(model.comparisonOriginal),try pixels(expected.image))
        XCTAssertEqual(try pixels(model.frame?.image),try pixels(current.image))
        XCTAssertNotEqual(try pixels(model.comparisonOriginal),try pixels(model.frame?.image))
        XCTAssertEqual(model.history,history)
        XCTAssertEqual(model.edit,edited)
        model.edit.light.exposure = -0.8
        model.render()
        try await waitForRender()
        XCTAssertEqual(try pixels(model.comparisonOriginal),try pixels(expected.image))
        XCTAssertNotEqual(try pixels(model.frame?.image),try pixels(current.image))
        try await model.clearPreviewCache()
        XCTAssertFalse(model.isComparing)
        XCTAssertNil(model.comparisonOriginal)
        model.toggleComparison()
        model.movePhoto(by: 1,among: photos)
        XCTAssertFalse(model.isComparing)
        for _ in 0..<400 where model.selectionLoading { try await Task.sleep(for: .milliseconds(25)) }
        try await waitForRender()
        XCTAssertEqual(model.active?.id,second.id)
        XCTAssertNil(model.comparisonOriginal)
        XCTAssertNil(model.comparisonDetail)
    }

    @MainActor
    func testPanoramaDismissalPreservesVisibleThumbnailsAndRecoversEvictedOnes() async throws {
        let engine = engine(), urls = try MobileSamples.create(in: folder.appendingPathComponent("thumbnail-lifecycle"))
        _ = try await engine.importPhotos(urls,skipDuplicates: true,progress: { _,_ in })
        let photos = try await engine.photos(), model = MobileWorkspaceModel(engine: engine)
        let first = photos[0], second = photos[1], third = photos[2]
        model.hdr = true
        model.thumbnailVisibility(first.id,visible: true); model.thumbnailVisibility(second.id,visible: true)
        await model.start()
        for _ in 0..<200 where model.thumbnails[first.id] == nil || model.thumbnails[second.id] == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        let original = try XCTUnwrap(model.thumbnails[first.id]), other = try XCTUnwrap(model.thumbnails[second.id])
        // Simulate a recently scrolled-off cell, already persisted to the disk cache.
        model.thumbnails[third.id] = try await engine.thumbnail(third,hdr: true)
        let before = await engine.renderCount
        model.beginPanorama()
        model.thumbnailVisibility(first.id,visible: false); model.thumbnailVisibility(second.id,visible: false)
        model.showGrid = false
        model.memoryWarning()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(model.thumbnails[first.id]?.image === original.image)
        XCTAssertTrue(model.thumbnails[second.id]?.image === other.image)
        XCTAssertNil(model.thumbnails[third.id],"Offscreen thumbnails should be evicted under pressure")
        model.endPanorama()
        XCTAssertTrue(model.showGrid)
        XCTAssertTrue(model.thumbnails[first.id]?.image === original.image)
        // A job cancels the queued load; completion must restart missing thumbnails.
        model.thumbnailVisibility(third.id,visible: true)
        model.importPhotos(urls)
        for _ in 0..<200 where model.busy || model.thumbnails[third.id] == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertFalse(model.busy); XCTAssertNotNil(model.thumbnails[third.id]); XCTAssertNil(model.error)
        let recovered = await engine.renderCount
        XCTAssertEqual(recovered,before,"Recovery must use persisted previews, not redevelop unchanged sources")
        await model.start() // Root .task restart is harmless.
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(model.thumbnails[first.id]?.image === original.image)
        // HDR/SDR changes refresh only the display variant, retaining disk/RAW reuse.
        model.toggleHDR()
        for _ in 0..<200 where model.thumbnails[first.id]?.image === original.image {
            try await Task.sleep(for: .milliseconds(25))
        }
        let expected = try await engine.thumbnail(first,hdr: false)
        XCTAssertTrue(model.thumbnails[first.id]?.image === expected.image)
        let afterToggle = await engine.renderCount; XCTAssertEqual(afterToggle,before)
    }

    @MainActor
    func testMemoryPressureRestartsMissingVisibleThumbnailsWithoutPanorama() async throws {
        let engine = engine(), urls = try MobileSamples.create(in: folder.appendingPathComponent("thumbnail-pressure"))
        _ = try await engine.importPhotos(urls,skipDuplicates: true,progress: { _,_ in })
        let photos = try await engine.photos()
        let model = MobileWorkspaceModel(engine: engine), photo = try XCTUnwrap(photos.first)
        model.thumbnailVisibility(photo.id,visible: true)
        await model.start()
        // Cancel the coalesced first load before it runs, just as a memory warning can.
        model.memoryWarning()
        for _ in 0..<200 where model.thumbnails[photo.id] == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertNotNil(model.thumbnails[photo.id]); XCTAssertNil(model.error)
    }

    @MainActor
    func testOfflineEditCannotKeepPreviousGridPixels() async throws {
        let worker = engine()
        let files = try MobileSamples.create(in: folder.appendingPathComponent("offline-edit"))
        _ = try await worker.importPhotos([files[0]], skipDuplicates: true, progress: { _, _ in })
        let photos = try await worker.photos()
        let photo = try XCTUnwrap(photos.first)
        let model = MobileWorkspaceModel(engine: worker)
        model.active = photo
        model.showGrid = false
        model.thumbnails[photo.id] = try await worker.thumbnail(photo, hdr: true)
        try FileManager.default.moveItem(at: photo.url, to: folder.appendingPathComponent("parked.tiff"))
        model.edit.film = .init(stock: .portra400)
        model.commit("Film")
        for _ in 0..<100 where model.thumbnails[photo.id] != nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertNil(model.thumbnails[photo.id])
        let saved = try await worker.edit(photo.id)
        XCTAssertEqual(saved.film.stock, .portra400)
        XCTAssertNotNil(model.previewErrors[photo.id])
    }

    @MainActor
    func testMultiSelectionDoesNotLoadOrReplaceTheActiveEditor() async throws {
        let model = MobileWorkspaceModel()
        let first = MobilePhoto(id: "first",name: "first",url: folder.appendingPathComponent("missing-first.tiff"),rating: 0,width: 768,height: 512)
        let second = MobilePhoto(id: "second",name: "second",url: folder.appendingPathComponent("missing-second.tiff"),rating: 0,width: 768,height: 512)
        model.active = first; model.selected = [first.id]
        model.edit.light.exposure = 0.7
        for _ in 0..<20 {
            model.toggleSelection(second)
            XCTAssertTrue(model.selected.contains(second.id))
            model.toggleSelection(second)
            XCTAssertFalse(model.selected.contains(second.id))
        }
        XCTAssertEqual(model.selected,[first.id]); XCTAssertEqual(model.active?.id,first.id)
        XCTAssertEqual(model.edit.light.exposure,0.7); XCTAssertFalse(model.selectionLoading)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertNil(model.error); XCTAssertEqual(model.active?.id,first.id)
        XCTAssertEqual(model.edit.light.exposure,0.7)
    }

    func testGridTapSequenceActsOnFirstTapAndKeepsDoubleTapOnSamePhoto() {
        var sequence = MobileGridTapSequence()
        XCTAssertEqual(sequence.action(photoID: "a",tapCount: 1,selectionMode: false),.select)
        XCTAssertEqual(sequence.action(photoID: "a",tapCount: 2,selectionMode: false),.open)
        // Rapid taps on different cells must select, not accidentally open the second cell.
        XCTAssertEqual(sequence.action(photoID: "a",tapCount: 1,selectionMode: false),.select)
        XCTAssertEqual(sequence.action(photoID: "b",tapCount: 2,selectionMode: false),.select)
        XCTAssertEqual(sequence.action(photoID: "a",tapCount: 3,selectionMode: false),.select)
        XCTAssertEqual(sequence.action(photoID: "a",tapCount: 1,selectionMode: false),.select)
        // Every tap remains an independent checkbox action while multi-selecting.
        XCTAssertEqual(sequence.action(photoID: "a",tapCount: 1,selectionMode: true),.toggleSelection)
        XCTAssertEqual(sequence.action(photoID: "a",tapCount: 2,selectionMode: true),.toggleSelection)
        XCTAssertEqual(sequence.action(photoID: "a",tapCount: 2,selectionMode: false),.select)
    }

    @MainActor
    func testPanoramaZoomKeepsLowResolutionPreviewWithoutReadingSources() async throws {
        let engine = engine(), urls = try MobileSamples.create(in: folder.appendingPathComponent("preview-only"))
        let photos = urls.map { MobilePhoto(id: $0.lastPathComponent,name: $0.lastPathComponent,url: $0,rating: 0,width: 768,height: 512) }
        let plan = try await engine.analyze(photos,options: .init(),positions: [:],sensor: nil,cancellation: .init(),progress: { _,_ in })
        let model = MobileWorkspaceModel()
        model.plan = plan; model.frame = try await engine.frame(plan,hdr: false)
        let preview = model.frame?.image
        // Missing originals would fail any attempted detail decode or composite.
        for url in urls { try FileManager.default.removeItem(at: url) }
        model.requestDetail(.init(rect: CGRect(x: 0.25,y: 0.25,width: 0.5,height: 0.5),scale: 1))
        XCTAssertFalse(model.detailStatus.isEmpty)
        let notice = model.detailStatus
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(model.detailStatus,notice)
        XCTAssertNil(model.detailFrame); XCTAssertNil(model.error)
        XCTAssertTrue(model.frame?.image === preview)
        model.requestDetail(nil)
        XCTAssertEqual(model.detailStatus,"")
    }

    @MainActor
    func testClosingPanoramaDiscardsTransientPreviewAndRestoresView() async throws {
        let model = MobileWorkspaceModel()
        let engine = engine(), urls = try MobileSamples.create(in: folder.appendingPathComponent("close-samples"))
        let photos = urls.map { MobilePhoto(id: $0.lastPathComponent,name: $0.lastPathComponent,url: $0,rating: 0,width: 768,height: 512) }
        let original = try await engine.frame(photos[0],edit: .neutral,hdr: false,edge: 256)
        let plan = try await engine.analyze(photos,options: .init(),positions: [:],sensor: nil,cancellation: .init(),progress: { _,_ in })
        model.active = photos[0]; model.thumbnails[photos[0].id] = original
        model.beginPanorama(); model.plan = plan; model.showGrid = false
        model.frame = try await engine.frame(plan,hdr: false)
        model.setPanoramaTone(.panoramaDefault) // pending asynchronous preview must not resurrect it
        model.endPanorama()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertNil(model.plan); XCTAssertNil(model.manifest)
        XCTAssertTrue(model.showGrid)
        XCTAssertTrue(model.frame?.image === original.image)
        XCTAssertFalse(model.rendering)
        model.endPanorama() // repeated dismissal is harmless
        XCTAssertTrue(model.showGrid)
    }

    func testDroppedDNGKeepsDeliveredExtensionDespiteCameraSuggestedName() async throws {
        let file = folder.appendingPathComponent("converted.dng")
        let bytes = Data("staging only".utf8)
        try bytes.write(to: file)
        let provider = NSItemProvider(object: file as NSURL)
        provider.suggestedName = "camera.CR3"
        let drop = try XCTUnwrap(MobilePhotoDrop(provider))
        let staged = try await drop.stage(in: folder.appendingPathComponent("stage"))
        XCTAssertEqual(staged.lastPathComponent, "camera.dng")
        XCTAssertEqual(try Data(contentsOf: staged), bytes)
    }

    @MainActor
    func testDroppedPhotosKeepBytesAndFolderWhenProviderFilesDisappear() async throws {
        let worker = engine()
        let collection = try await worker.createFolder("Dropped")
        let model = MobileWorkspaceModel(engine: worker)
        await model.start()
        model.chooseFolder(.folder(collection.id))
        let originals = try MobileSamples.create(in: folder.appendingPathComponent("drop"))
        let photos = try originals.prefix(2).map { try Data(contentsOf: $0) }
        let providers = photos.map { data in
            let provider = NSItemProvider()
            provider.suggestedName = "../same.tiff"
            provider.registerDataRepresentation(forTypeIdentifier: "public.tiff", visibility: .all) { complete in
                complete(data, nil)
                return nil
            }
            return provider
        }
        let text = NSItemProvider(object: "Ignore" as NSString)
        XCTAssertFalse(model.importDroppedPhotos([text]))
        XCTAssertTrue(model.importDroppedPhotos(providers + [text]))
        XCTAssertFalse(model.importDroppedPhotos(providers))
        for _ in 0..<400 where model.busy { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertFalse(model.busy)
        XCTAssertNil(model.error)
        XCTAssertEqual(model.folderPhotos.count, 2)
        XCTAssertEqual(Set(try model.folderPhotos.map { try Data(contentsOf: $0.url) }), Set(photos))
        let file = NSItemProvider(object: originals[2] as NSURL)
        let drop = try XCTUnwrap(MobilePhotoDrop(file))
        let staged = try await drop.stage(in: folder.appendingPathComponent("stage"))
        XCTAssertEqual(try Data(contentsOf: staged), try Data(contentsOf: originals[2]))
    }

    func testFilmSimulationRendersAndRoundTripsThroughTheIPadLibrary() async throws {
        let worker = engine()
        let urls = try MobileSamples.create(in: folder.appendingPathComponent("film"))
        _ = try await worker.importPhotos([urls[0]], skipDuplicates: true, progress: { _, _ in })
        let photos = try await worker.photos()
        let photo = try XCTUnwrap(photos.first)
        var source = EditModel.neutral
        source.light.blackOffset = LightGroup.blackOffset(fromSlider: 1.2)
        source.light.exposure = -0.25
        var edited = source
        // At 512 px this format exercises the MTF bank as well as the colour grid.
        edited.film = FilmSettings(stock: .portra400, exposure: 0.75, mtf: true, grain: true, format: .aps)
        XCTAssertFalse(edited.decodesDifferently(from: source))
        let before = try await worker.frame(photo, edit: source, hdr: false, edge: 512)
        let after = try await worker.frame(photo, edit: edited, hdr: false, edge: 512)
        XCTAssertNotEqual(try XCTUnwrap(before.histogram).binsDigest(), try XCTUnwrap(after.histogram).binsDigest())
        XCTAssertNil(before.histogram?.filmInput)
        let meter = try XCTUnwrap(after.histogram?.filmInput)
        XCTAssertGreaterThan(meter.sampleCount, 0)
        let hdr = try await worker.frame(photo, edit: edited, hdr: true, edge: 512)
        XCTAssertEqual(hdr.histogram?.filmInput, meter)
        var developed = edited
        developed.light.exposure += 1
        let brighter = try await worker.frame(photo, edit: developed, hdr: true, edge: 512)
        let brighterInput = try XCTUnwrap(brighter.histogram?.filmInput)
        XCTAssertNotEqual(brighterInput, meter)
        XCTAssertNotEqual(brighter.histogram?.binsDigest(), hdr.histogram?.binsDigest())
        developed.film.stock = .rdpIII
        let slide = try await worker.frame(photo, edit: developed, hdr: true, edge: 512)
        XCTAssertEqual(slide.histogram?.filmInput, brighterInput)
        XCTAssertNotEqual(slide.histogram?.binsDigest(), brighter.histogram?.binsDigest())

        var history = EditHistory(baseline: source)
        history.commit(edited, label: L10n.tr("film.title"), coalesce: false)
        try await worker.save(edited, history: history, id: photo.id)
        let reopened = engine()
        let saved = try await reopened.edit(photo.id)
        XCTAssertEqual(saved.film, edited.film)
        XCTAssertEqual(saved.light, source.light)
        var restored = try await reopened.history(photo.id)
        XCTAssertEqual(restored.undo()?.film, .identity)
        XCTAssertEqual(restored.redo()?.film, edited.film)
        let cached = try await reopened.frame(photo, edit: saved, hdr: false, edge: 512)
        XCTAssertEqual(cached.histogram?.binsDigest(), after.histogram?.binsDigest())
        XCTAssertEqual(cached.histogram?.filmInput, meter)
    }

    func testAdditionalKodakStocksUseThePackagedTables() async throws {
        let worker = engine()
        let urls = try MobileSamples.create(in: folder.appendingPathComponent("kodak"))
        _ = try await worker.importPhotos([urls[0]], skipDuplicates: true, progress: { _, _ in })
        let photos = try await worker.photos()
        let photo = try XCTUnwrap(photos.first)
        let reference = try await worker.frame(photo, edit: .neutral, hdr: false, edge: 512)
        let stocks: [FilmStock] = [.portra800, .gold200]
        for stock in stocks {
            let edit = EditModel(film: .init(stock: stock, mtf: true, grain: true, format: .aps))
            XCTAssertEqual(edit.film.mtf, stock.supportsMTF)
            let frame = try await worker.frame(photo, edit: edit, hdr: false, edge: 512)
            XCTAssertNotEqual(try XCTUnwrap(frame.histogram).binsDigest(), try XCTUnwrap(reference.histogram).binsDigest())
        }
    }

    func testLegacyGrainIsInactiveAndOnlyFilmCanCopyGrain() {
        var edit = EditModel(film: .init(stock: .portra400, grain: true))
        edit.effects.grain = 80
        edit.effects.dehaze = 15
        XCTAssertFalse(edit.renderStages.contains(.grain))
        XCTAssertTrue(edit.renderStages.contains(.film))
        let copy = EditSnapshot.capture(edit).applied(to: .neutral)
        XCTAssertEqual(copy.effects.grain, 0)
        XCTAssertEqual(copy.effects.dehaze, 15)
        XCTAssertTrue(copy.film.grain)
    }

    func testFilmStockCapabilitiesAndCopyingKeepLightIndependent() throws {
        let unavailable = Set(FilmStock.allCases.filter { !$0.supportsMTF })
        XCTAssertEqual(unavailable, [.proImage100, .gold200, .ultraMax400])
        var edit = EditModel(film: .init(stock: .vision5207, exposure: -0.5, mtf: true, grain: true, format: .fourByFive))
        edit.film.stock = .ultraMax400
        XCTAssertFalse(edit.film.mtf)
        XCTAssertTrue(edit.film.grain)
        XCTAssertEqual(edit.film.format, .fourByFive)
        var target = EditModel.neutral
        target.light.exposure = 1.25
        let copy = EditSnapshot.capture(edit).filtered(to: [.film])
        let preset = Preset(name: "Film", fromSections: [.film], of: edit)
        for value in [copy.applied(to: target), preset.apply(to: target)] {
            XCTAssertEqual(value.film, edit.film)
            XCTAssertEqual(value.light, target.light)
        }
        edit.film.stock = nil
        XCTAssertEqual(edit.film, .identity)
    }

    func testImportDuplicatesRenderAndPersistentHistory() async throws {
        let engine = engine(), urls = try MobileSamples.create(in: folder.appendingPathComponent("samples"))
        let first = try await engine.importPhotos(urls, skipDuplicates: true, progress: { _,_ in })
        XCTAssertEqual(first.added, 3)
        let duplicate = try await engine.importPhotos(urls, skipDuplicates: true, progress: { _,_ in })
        XCTAssertEqual(duplicate.added, 0)
        let copies = try await engine.importPhotos([urls[0]], skipDuplicates: false, progress: { _,_ in })
        XCTAssertEqual(copies.added, 1)
        let photos = try await engine.photos()
        XCTAssertEqual(photos.count, 4)
        let photo = try XCTUnwrap(photos.first)
        var edit = EditModel.neutral
        let original = try await engine.frame(photo, edit: edit, hdr: false, edge: 256)
        XCTAssertGreaterThan(try XCTUnwrap(original.histogram).sampleCount, 0)
        edit.light.exposure = 1.0
        let changed = try await engine.frame(photo, edit: edit, hdr: false, edge: 256)
        XCTAssertNotEqual(original.histogram?.binsDigest(), changed.histogram?.binsDigest())
        var history = EditHistory(baseline: .neutral)
        history.commit(edit, label: "Exposure", coalesce: false)
        try await engine.save(edit, history: history, id: photo.id)
        let reopened = self.engine()
        let saved = try await reopened.edit(photo.id)
        XCTAssertEqual(saved.light.exposure, 1)
        var savedHistory = try await reopened.history(photo.id)
        XCTAssertEqual(savedHistory.undo()?.light.exposure, 0)
        let thumb = try await engine.thumbnail(photo, hdr: false)
        let cached = try await reopened.thumbnail(photo, hdr: false)
        XCTAssertEqual(thumb.histogram, cached.histogram)
        XCTAssertEqual(thumb.image.width, cached.image.width)
    }

    func testDNGCatalogUsesFullSizeAndRepairsLegacyPreviewDimensions() async throws {
        let url = folder.appendingPathComponent("panorama-6000.DNG")
        let image = CIImage(color: CIColor(red: 0.2,green: 0.4,blue: 0.6))
            .cropped(to: CGRect(x: 0,y: 0,width: 6000,height: 4304))
        try LinearDNGWriter.write(image: image,context: CIContext(options: [.cacheIntermediates: false]),to: url)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL,nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [String: Any])
        XCTAssertEqual((properties[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue,512)
        XCTAssertEqual((properties[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue,367)
        let metadata = try MetadataReader.read(url)
        XCTAssertEqual(metadata.width,6000); XCTAssertEqual(metadata.height,4304)

        let engine = engine()
        _ = try await engine.importPhotos([url],skipDuplicates: true,progress: { _,_ in })
        let imported = try await engine.photos()
        let photo = try XCTUnwrap(imported.first)
        XCTAssertEqual(photo.width,6000); XCTAssertEqual(photo.height,4304)
        var edit = EditModel.neutral; edit.light.exposure = 0.7
        var history = EditHistory(baseline: .neutral)
        history.commit(edit,label: "Exposure",coalesce: false)
        try await engine.save(edit,history: history,id: photo.id)
        let catalog = try Catalog.open(at: folder.appendingPathComponent("Test.photonslibrary"))
        try catalog.setRating(4,forAsset: photo.id)
        // Simulate an existing library written by the old IFD0-only reader.
        try await catalog.dbQueue.write { db in
            try db.execute(sql: "UPDATE assets SET width = 512, height = 367 WHERE id = ?",arguments: [photo.id])
        }
        let before = try XCTUnwrap(catalog.asset(id: photo.id))
        let sourceHash = try FileHasher.sha256(of: photo.url)
        let reopened = self.engine()
        let corrected = try await reopened.photos()
        XCTAssertEqual(corrected.count,1); XCTAssertEqual(corrected[0].id,photo.id)
        XCTAssertEqual(corrected[0].width,6000); XCTAssertEqual(corrected[0].height,4304)
        let after = try XCTUnwrap(catalog.asset(id: photo.id))
        XCTAssertEqual(after.width,6000); XCTAssertEqual(after.height,4304)
        XCTAssertEqual(after.rating,4); XCTAssertEqual(after.contentHash,before.contentHash)
        XCTAssertEqual(after.developJson,before.developJson); XCTAssertEqual(after.historyEnd,before.historyEnd)
        XCTAssertEqual(after.editTime,before.editTime); XCTAssertEqual(after.renderVersion,before.renderVersion)
        XCTAssertEqual(try FileHasher.sha256(of: photo.url),sourceHash)
        var savedHistory = try await reopened.history(photo.id)
        XCTAssertEqual(savedHistory.undo()?.light.exposure,0)
        let renderCount = await reopened.renderCount
        XCTAssertEqual(renderCount,0,"Dimension repair must not render photos or invalidate preview caches")
        XCTAssertEqual(try catalog.repairDNGPreviewDimensions(),0,"Repair must be idempotent")
    }

    func testDNGDimensionRepairSkipsMissingSourcesAndSmallImages() async throws {
        let library = folder.appendingPathComponent("Test.photonslibrary")
        let catalog = try Catalog.create(at: library)
        for (name,width,height) in [("portrait",400,600),("small",96,64)] {
            let url = folder.appendingPathComponent(name + ".dng")
            let image = CIImage(color: CIColor(red: 0.3,green: 0.4,blue: 0.5))
                .cropped(to: CGRect(x: 0,y: 0,width: width,height: height))
            try LinearDNGWriter.write(image: image,context: CIContext(options: [.cacheIntermediates: false]),to: url)
            let summary = try ImportService(catalog: catalog).run(sources: [url],options: .init(mode: .reference))
            let id = try XCTUnwrap(summary.addedAssetIDs.first)
            let asset = try XCTUnwrap(catalog.asset(id: id))
            XCTAssertEqual(asset.width,width); XCTAssertEqual(asset.height,height)
            if name == "portrait" {
                try await catalog.dbQueue.write { db in
                    try db.execute(sql: "UPDATE assets SET width = 341, height = 512 WHERE id = ?",arguments: [id])
                }
                let holding = url.appendingPathExtension("offline")
                try FileManager.default.moveItem(at: url,to: holding)
                XCTAssertEqual(try catalog.repairDNGPreviewDimensions(),0)
                XCTAssertEqual(try catalog.asset(id: id)?.width,341)
                try FileManager.default.moveItem(at: holding,to: url)
                XCTAssertEqual(try catalog.repairDNGPreviewDimensions(),1)
                XCTAssertEqual(try catalog.asset(id: id)?.width,400)
                XCTAssertEqual(try catalog.asset(id: id)?.height,600)
            }
        }
        XCTAssertEqual(try catalog.repairDNGPreviewDimensions(),0)
        XCTAssertEqual(try catalog.assets().first { $0.filename == "small.dng" }?.width,96)
    }

    @MainActor
    func testSliceTargetsMatchGridAndSingleView() {
        let model = MobileWorkspaceModel()
        let a = MobilePhoto(id: "a", name: "A", url: folder.appendingPathComponent("a.tif"), rating: 0, width: 768, height: 512)
        let b = MobilePhoto(id: "b", name: "B", url: folder.appendingPathComponent("b.tif"), rating: 0, width: 768, height: 512)
        model.photos = [a, b]
        model.active = a
        model.showGrid = true
        model.selected = [a.id]
        model.toggleSelection(a)
        XCTAssertTrue(model.slicePhotos.isEmpty)
        model.toggleSelection(b)
        XCTAssertEqual(model.slicePhotos.map(\.id), [b.id])
        model.showGrid = false
        XCTAssertEqual(model.slicePhotos.map(\.id), [a.id])
    }

    func testSliceOutputSettingsRespectContainerAndDepth() throws {
        var options = SliceOutputOptions()
        for format in ExportFormat.availableHere {
            options.encoding.format = format.rawValue
            for kind in options.availableKinds + [.none] {
                options.encoding.hdr = kind != .none
                options.hdrKinds[format] = kind
                let preset = try options.preset.validated()
                XCTAssertEqual(preset.hdrKind, kind)
                XCTAssertEqual(preset.bitDepth, preset.effectiveBitDepth)
                XCTAssertNil(preset.longEdge)
                XCTAssertEqual(preset.metadataLevel, .none)
                if kind == .gainMap {
                    XCTAssertNotEqual(format, .avif)
                    XCTAssertEqual(preset.hdr?.gainMap, .apple)
                }
            }
        }
        options.encoding.format = "tiff"
        options.encoding.tiffBitDepth = 8
        options.encoding.hdr = true
        XCTAssertEqual(try options.preset.validated().bitDepth, 16)
    }

    func testSliceSourcesUseUprightDimensionsAndEachPhotosEdits() async throws {
        let worker = engine()
        let urls = try MobileSamples.create(in: folder.appendingPathComponent("slice-input"))
        _ = try await worker.importPhotos(Array(urls.prefix(2)), skipDuplicates: true, progress: { _, _ in })
        var photos = try await worker.photos()
        let first = try XCTUnwrap(photos.first)
        XCTAssertEqual(photos.count, 2)
        let second = try XCTUnwrap(photos.last)
        var saved = EditModel.neutral
        saved.light.exposure = -0.75
        saved.geometry.crop = .init(x: 0.25, y: 0, width: 0.5, height: 1)
        try await worker.save(saved, history: .init(baseline: saved), id: second.id)
        var active = EditModel.neutral
        active.geometry.quarterTurns = 1
        active.light.exposure = 0.5
        // Simulate catalog sizes recorded from embedded previews.
        photos[0].width = 32
        photos[0].height = 24
        let sources = try await worker.sliceSources(photos, activeID: first.id, activeEdit: active)
        XCTAssertEqual(sources.map(\.id), [first.id, second.id])
        XCTAssertEqual(sources.first?.size, ImageSize(width: 512, height: 768))
        XCTAssertEqual(sources.first?.edit.light.exposure, 0.5)
        XCTAssertEqual(sources.last?.size, ImageSize(width: 384, height: 512))
        XCTAssertEqual(sources.last?.edit.light.exposure, -0.75)
    }

    func testSliceExportWritesHDRAndSDRGroupsAndProtectsCancelledReplacement() async throws {
        let worker = engine()
        let url = try makeFlat(name: "mosaic.dng", exposure: 1)
        let photo = MobilePhoto(id: "raw", name: "mosaic.dng", url: url, rating: 0, width: 32, height: 24)
        var edit = EditModel.neutral
        edit.light.exposure = 2.5
        let sources = try await worker.sliceSources([photo], activeID: photo.id, activeEdit: edit)
        let source = try XCTUnwrap(sources.first)
        let parent = folder.appendingPathComponent("Exports")
        let destination = SocialMediaSliceExporter.outputDirectory(source: url, parent: parent)
        XCTAssertEqual(destination.lastPathComponent, "slice_mosaic")
        var settings = SliceSettings()
        settings.width = 1800
        settings.height = 2400
        settings.fill = 20
        let layout = try SliceLayout.plan(size: source.size, settings: settings)
        XCTAssertEqual(layout.count, 2)
        func job(_ format: ExportFormat, hdr: Bool, replace: Bool) -> MobileSliceJob {
            var options = settings
            var output = SliceOutputOptions()
            output.encoding.format = format.rawValue
            output.encoding.hdr = hdr
            output.encoding.quality = 0.68
            output.color = .displayP3
            options.exportPreset = output.preset
            return MobileSliceJob(source: source, settings: options, layout: layout, destination: destination, replace: replace)
        }
        let manifestURL = destination.appendingPathComponent("slices.json")
        let note = destination.appendingPathComponent("note.txt")
        let hdr = job(.heic, hdr: true, replace: false)
        let sdr = job(.png, hdr: false, replace: true)
        for request in [hdr, sdr] {
            let preset = request.settings.exportPreset
            if request.replace {
                let previous = try Data(contentsOf: manifestURL)
                try Data("keep".utf8).write(to: note)
                let token = CancellationToken()
                do {
                    _ = try await worker.exportSlice(request, cancellation: token) { done, _ in
                        if done == 1 { token.cancel() }
                    }
                    XCTFail("Cancelled replacement was published")
                } catch is CancellationError {}
                XCTAssertEqual(try Data(contentsOf: manifestURL), previous)
                XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("mosaic_slice_001.heic").path))
                XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("mosaic_slice_001.png").path))
            }
            let progress = OSAllocatedUnfairLock(initialState: [Int]())
            let output = try await worker.exportSlice(request, cancellation: .init()) { done, total in
                XCTAssertEqual(total, 2)
                progress.withLock { $0.append(done) }
            }
            XCTAssertEqual(output, destination)
            XCTAssertEqual(progress.withLock { $0 }, [1, 2])
            let manifest = try JSONDecoder().decode(SliceManifest.self, from: Data(contentsOf: manifestURL))
            XCTAssertEqual(manifest.files, ["mosaic_slice_001", "mosaic_slice_002"].map { $0 + "." + preset.format.fileExtension })
            XCTAssertEqual(manifest.settings.fill, 20)
            XCTAssertEqual(manifest.settings.exportPreset.quality, 0.68)
            XCTAssertEqual(manifest.hdr != nil, preset.isHDR)
            for name in manifest.files {
                let file = destination.appendingPathComponent(name)
                let image = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
                XCTAssertEqual(CGImageSourceGetType(image) as String?, preset.format.utType.identifier)
                let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any])
                XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, 1800)
                XCTAssertEqual(props[kCGImagePropertyPixelHeight] as? Int, 2400)
                XCTAssertEqual(props[kCGImagePropertyDepth] as? Int, preset.effectiveBitDepth)
                XCTAssertEqual(props[kCGImagePropertyProfileName] as? String, "Display P3")
                if preset.isHDR {
                    XCTAssertNotNil(CGImageSourceCopyAuxiliaryDataInfoAtIndex(image, 0, kCGImageAuxiliaryDataTypeHDRGainMap))
                }
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("mosaic_slice_002.heic").path))
        XCTAssertEqual(try Data(contentsOf: note), Data("keep".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: parent.path), ["slice_mosaic"])
    }

    func testSliceDefaultJPEGIncludesHDRAndNoSourceMetadata() async throws {
        let worker = engine()
        let url = try makeFlat(name: "sample.dng", exposure: 1, orientation: 6)
        let photo = MobilePhoto(id: "portrait", name: "sample.dng", url: url, rating: 0, width: 320, height: 240)
        let sources = try await worker.sliceSources([photo], activeID: photo.id, activeEdit: .neutral)
        let source = try XCTUnwrap(sources.first)
        var settings = SliceSettings()
        settings.width = 1800
        settings.height = 2400
        settings.fill = 20
        settings.exportPreset = SliceOutputOptions().preset
        let destination = SocialMediaSliceExporter.outputDirectory(source: url, parent: folder)
        let layout = try SliceLayout.plan(size: source.size, settings: settings)
        let job = MobileSliceJob(source: source, settings: settings, layout: layout, destination: destination, replace: false)
        _ = try await worker.exportSlice(job, cancellation: .init(), progress: { _, _ in })
        let file = destination.appendingPathComponent("sample_slice_001.jpg")
        let image = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
        XCTAssertNotNil(CGImageSourceCopyAuxiliaryDataInfoAtIndex(image, 0, kCGImageAuxiliaryDataTypeHDRGainMap))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any])
        XCTAssertNil(props[kCGImagePropertyGPSDictionary])
        XCTAssertEqual(settings.exportPreset.metadataLevel, .none)
        XCTAssertEqual(settings.quality, 95)
    }

    func testSliceBudgetAndPreflightRejectBeforeRenderingOrWriting() async throws {
        let worker = MobileEngine(libraryURL: folder.appendingPathComponent("Test.photonslibrary"),
                                  exportMemoryBudget: { 300_000_000 })
        let url = try makeFlat(name: "portrait.dng", exposure: 1, orientation: 6)
        let photo = MobilePhoto(id: "portrait", name: "portrait.dng", url: url, rating: 0, width: 320, height: 240)
        let sources = try await worker.sliceSources([photo], activeID: photo.id, activeEdit: .neutral)
        let source = try XCTUnwrap(sources.first)
        XCTAssertEqual(source.size, ImageSize(width: 240, height: 320))
        let destination = SocialMediaSliceExporter.outputDirectory(source: url, parent: folder)
        let settings = SliceSettings()
        let layout = try SliceLayout.plan(size: source.size, settings: settings)
        func request(_ settings: SliceSettings) -> MobileSliceJob {
            .init(source: source, settings: settings, layout: layout, destination: destination, replace: false)
        }
        let cancelled = CancellationToken()
        cancelled.cancel()
        do {
            _ = try await worker.exportSlice(request(settings), cancellation: cancelled, progress: { _, _ in })
            XCTFail("Cancelled requests must stop before decoding")
        } catch is CancellationError {}
        var changed = settings
        changed.fill = 60
        do {
            _ = try await worker.exportSlice(request(changed), cancellation: .init(), progress: { _, _ in })
            XCTFail("The layout is stale")
        } catch SliceError.invalid(let key) { XCTAssertEqual(key, "slices.error.changed") }
        do {
            _ = try await worker.exportSlice(request(settings), cancellation: .init(), progress: { _, _ in })
            XCTFail("The output tile exceeds the device's budget")
        } catch MobileError.message(let reason) {
            XCTAssertTrue(reason.contains(ByteCountFormatter.string(fromByteCount: 300_000_000, countStyle: .memory)))
        }
        let renders = await worker.renderCount
        XCTAssertEqual(renders, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testTIFFCompressionOnPhotoExport() async throws {
        let worker = engine()
        let urls = try MobileSamples.create(in: folder.appendingPathComponent("tiff-input"))
        _ = try await worker.importPhotos([urls[0]], skipDuplicates: true, progress: { _, _ in })
        let photos = try await worker.photos()
        let photo = try XCTUnwrap(photos.first)
        var settings = MobileExportSettings()
        settings.format = "tiff"
        settings.hdr = false
        settings.longEdge = 160
        XCTAssertEqual(settings.tiffCompression, .zip)
        let cases: [(TIFFCompression, Int, Int)] = [(.zip, 16, 8), (.lzw, 16, 5), (.uncompressed, 8, 1), (.jpeg, 8, 7)]
        for (mode, depth, tag) in cases {
            settings.tiffCompression = mode
            settings.tiffBitDepth = depth
            XCTAssertTrue(settings.tiffChoices(sourceLongEdge: photo.width).contains(mode))
            let output = try await worker.export(photo: photo, edit: .neutral, plan: nil, manifest: nil,
                                                 settings: settings, cancellation: .init(), progress: { _, _ in })
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(output as CFURL, nil))
            let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            let tiff = try XCTUnwrap(props[kCGImagePropertyTIFFDictionary] as? [CFString: Any])
            XCTAssertEqual(tiff[kCGImagePropertyTIFFCompression] as? Int, tag)
            XCTAssertEqual(props[kCGImagePropertyProfileName] as? String, "Rec. ITU-R BT.2020-1; sRGB Gamma")
            XCTAssertEqual(props[kCGImagePropertyDepth] as? Int, depth)
        }
    }

    @MainActor
    func testLowBudgetPanoramaKeepsPlanAndCanRetryExport() async throws {
        let engine = MobileEngine(libraryURL: folder.appendingPathComponent("Test.photonslibrary"),
                                  exportMemoryBudget: { 264_000_000 })
        let urls = try MobileSamples.create(in: folder.appendingPathComponent("budget-input"))
        _ = try await engine.importPhotos(urls, skipDuplicates: true, progress: { _,_ in })
        let photos = try await engine.photos()
        let plan = try await engine.analyze(photos, options: .init(), positions: [:], sensor: nil,
                                            cancellation: .init(), progress: { _,_ in })
        let model = MobileWorkspaceModel(engine: engine)
        model.beginPanorama()
        model.plan = plan
        for format in ["dng", "tiff"] {
            var settings = MobileExportSettings()
            settings.format = format
            settings.longEdge = 0
            let failed = expectation(description: "Full-size budget failure: " + format)
            model.export(settings, onFailure: { message in
                XCTAssertTrue(message.contains("MB"))
                failed.fulfill()
            }, onSaved: { XCTFail("Failed export dismissed the workspace") })
            await fulfillment(of: [failed], timeout: 15)
            XCTAssertNotNil(model.plan)
            settings.longEdge = 128
            let saved = expectation(description: "Scaled retry: " + format)
            model.export(settings, onFailure: { XCTFail($0) }, onSaved: { saved.fulfill() })
            await fulfillment(of: [saved], timeout: 30)
            let output = try XCTUnwrap(model.output)
            XCTAssertEqual(try PanoramaSource(url: output).size.width, 128, accuracy: 1)
        }
    }

    func testSingleDNGReportsMeasuredExportStages() async throws {
        let engine = engine(), urls = try MobileSamples.create(in: folder.appendingPathComponent("samples"))
        _ = try await engine.importPhotos([urls[0]], skipDuplicates:true, progress:{ _,_ in })
        let photos = try await engine.photos()
        var settings = MobileExportSettings()
        settings.format = "dng"
        let events = OSAllocatedUnfairLock(initialState: [Double]())
        _ = try await engine.export(photo:photos.first, edit:.neutral, plan:nil, manifest:nil, settings:settings,
                                    cancellation:.init(), progress:{ _, fraction in
            if let fraction { events.withLock { $0.append(fraction) } }
        })
        let values = events.withLock { $0 }
        XCTAssertEqual(values, values.sorted())
        XCTAssertTrue(values.contains { $0 > 0 && $0 < 0.92 })
        XCTAssertEqual(Array(values.suffix(4)), [0.93, 0.94, 0.95, 1])
    }

    func testPanoramaCoverageCropExportsPixelsBeforeSizingAndReimportsOnce() async throws {
        let engine = engine(), urls = try MobileSamples.create(in: folder.appendingPathComponent("crop-export"))
        let photos = urls.map { MobilePhoto(id: $0.lastPathComponent,name: $0.lastPathComponent,url: $0,rating: 0,width: 768,height: 512) }
        var options = PanoramaOptions(); options.avoidMotion = false
        var plan = try await engine.analyze(photos,options: options,positions: [:],sensor: nil,cancellation: .init(),progress: { _,_ in })
        // Asymmetric margins exercise both axes and make the cropped long edge shorter.
        let placement = PanoramaTransform.translation(CGPoint(x: 240, y: 110)).multiplied(by: .scale(0.76, 0.66))
        plan.warps = plan.origins.map { placement.multiplied(by: .translation($0)) }
        plan = try await engine.updatePanorama(plan,options: options,cancellation: .init())
        let crop = try XCTUnwrap(plan.coverage?.nativeCrop)
        XCTAssertLessThan(crop.width, plan.size.width)
        XCTAssertEqual(crop.size,plan.outputSize(cropUncovered: true))
        var manifest = PanoramaManifest(plan: plan,profileID: UUID(),profileName: "Test profile")
        manifest.initialCrop = plan.coverage?.editableCrop
        for (format, edge) in [("dng", 419), ("tiff", 0)] {
            var settings = MobileExportSettings()
            settings.cropUncovered = true; settings.format = format; settings.hdr = format == "dng"; settings.longEdge = edge
            let file = try await engine.export(photo: nil,edit: .neutral,plan: plan,manifest: manifest,settings: settings,
                                               cancellation: .init(),progress: { _,_ in })
            let pixels = try PanoramaSource(url: file).size
            if edge > 0 {
                XCTAssertEqual(pixels.width,Double(edge),accuracy: 1)
                XCTAssertEqual(pixels.height,Double(edge) * crop.height / crop.width,accuracy: 1)
            } else {
                XCTAssertEqual(pixels,crop.size)
                let image = try XCTUnwrap(CIImage(contentsOf: file))
                let width = Int(pixels.width), height = Int(pixels.height)
                var rgba = [UInt8](repeating: 0,count: width * height * 4)
                CIContext().render(image,toBitmap: &rgba,rowBytes: width * 4,bounds: image.extent,format: .RGBA8,
                                   colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
                XCTAssertTrue(stride(from: 0,to: rgba.count,by: 4).allSatisfy { rgba[$0] > 0 || rgba[$0+1] > 0 || rgba[$0+2] > 0 },
                              "Generated samples have no black pixels, including along the crop boundary")
            }
            let saved = try XCTUnwrap(PanoramaManifest.read(from: file))
            XCTAssertEqual(saved.profileID,manifest.profileID)
            XCTAssertNil(saved.initialCrop)
            XCTAssertEqual(saved.canvasPoint(u: 0,v: 0).x,crop.minX / plan.size.width,accuracy: 1e-8)
            XCTAssertEqual(saved.canvasPoint(u: 1,v: 1).y,crop.maxY / plan.size.height,accuracy: 1e-8)
            let imported = try await engine.photos()
            let photo = try XCTUnwrap(imported.first { $0.name == file.lastPathComponent })
            let edit = try await engine.edit(photo.id)
            XCTAssertEqual(edit.geometry.cropRect,.full)
        }
        XCTAssertEqual(plan.outputSize,plan.size)
    }

    func testPanoramaAlignmentScaledLosslessExportAndMetadata() async throws {
        let engine = engine(), urls = try MobileSamples.create(in: folder.appendingPathComponent("samples"))
        _ = try await engine.importPhotos(urls, skipDuplicates: true, progress: { _,_ in })
        let photos = try await engine.photos()
        var options = PanoramaOptions(); options.matchExposure = false; options.avoidMotion = false
        let plan = try await engine.analyze(photos, options: options, positions: [:], sensor: nil,
                                           cancellation: .init(), progress: { _,_ in })
        XCTAssertEqual(plan.sources.count, 3)
        XCTAssertEqual(plan.size.width, 1208, accuracy: 3)
        XCTAssertEqual(plan.size.height, 512, accuracy: 3)
        XCTAssertEqual(plan.origins[1].x - plan.origins[0].x, 220, accuracy: 2)
        let composite = try PanoramaEngine().renderComposite(plan, outputLongEdge: 604)
        XCTAssertEqual(composite.extent.width, 604, accuracy: 1)
        XCTAssertEqual(composite.extent.height, 256, accuracy: 1)
        var settings = MobileExportSettings(); settings.format = "dng"; settings.longEdge = 604
        let output = try await engine.export(photo: nil, edit: .neutral, plan: plan, manifest: nil, settings: settings,
                                             cancellation: .init(), progress: { _,_ in })
        XCTAssertTrue(output.lastPathComponent.hasPrefix("Sample-01_pano"))
        let manifest = try XCTUnwrap(PanoramaManifest.read(from: output))
        XCTAssertEqual(manifest.frames.count, 3)
        XCTAssertEqual(manifest.canvas.width, plan.size.width)
        let imageSource = try XCTUnwrap(CGImageSourceCreateWithURL(output as CFURL, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [String: Any])
        // IFD0 is the embedded preview; CIRAWFilter resolves the full-resolution SubIFD.
        XCTAssertEqual(try PanoramaSource(url: output).size.width, 604, accuracy: 1)
        let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        XCTAssertEqual((tiff?[kCGImagePropertyTIFFCompression as String] as? NSNumber)?.intValue, 7)
        settings.longEdge = 0
        let full = try await engine.export(photo: nil,edit: .neutral,plan: plan,manifest: nil,settings: settings,cancellation: .init(),progress: { _,_ in })
        XCTAssertEqual(try PanoramaSource(url: full).size,plan.outputSize,"Full resolution must not silently retain a long-edge cap")
        let imported = try await engine.photos()
        XCTAssertEqual(imported.count, 5)
        let frame = try await engine.frame(plan, hdr: false)
        XCTAssertNotNil(frame.histogram)
        // A resized/cropped ordinary export of a reimported DNG must keep its original stitch geometry.
        let reimported = try XCTUnwrap(imported.first { $0.name == output.lastPathComponent })
        XCTAssertEqual(reimported.width,604); XCTAssertEqual(reimported.height,256)
        let fullPhoto = try XCTUnwrap(imported.first { $0.name == full.lastPathComponent })
        XCTAssertEqual(fullPhoto.width,Int(plan.outputSize.width))
        XCTAssertEqual(fullPhoto.height,Int(plan.outputSize.height))
        var cropEdit = EditModel.neutral; cropEdit.geometry.crop = .init(x: 0.25,y: 0.125,width: 0.5,height: 0.75)
        settings.format = "tiff"; settings.hdr = false; settings.longEdge = 160
        let copy = try await engine.export(photo: reimported,edit: cropEdit,plan: nil,manifest: nil,settings: settings,
                                          cancellation: .init(),progress: { _,_ in })
        let carried = try XCTUnwrap(PanoramaManifest.read(from: copy))
        XCTAssertEqual(carried.frames.count,3)
        let point = carried.canvasPoint(u: 0.25,v: 0.5)
        XCTAssertEqual(point.x,0.375,accuracy: 1e-8); XCTAssertEqual(point.y,0.5,accuracy: 1e-8)
    }

    func testBundledProfilesUseMeasuredStopsOnIPad() async throws {
        let profiles = try await engine().profiles()
        for (name, count) in [("APO-Digitar 43XL + iiic", 45), ("APO-Digitar 80N", 6)] {
            let summary = try XCTUnwrap(profiles.first { $0.name == name })
            let profile = try LCCProfileStore().load(summary.id)
            XCTAssertEqual(profile.captures.count, count)
            XCTAssertEqual(profile.captures.map(\.shiftX).min(), -18.08)
            XCTAssertEqual(profile.captures.map(\.shiftX).max(), 18.16)
            XCTAssertEqual(profile.captures.map(\.shiftY).min(), -18.35)
            XCTAssertEqual(profile.captures.map(\.shiftY).max(), 24.81)
            XCTAssertNotNil(summary.resolvedEndStops)
        }
        for name in ["APO-Digitar 43XL + 2i", "APO-Digitar 60XL + 2i",
                     "APO Sironar Digital 105/5.6", "APO-Digitar 120AA", "APO-Digitar 120N"] {
            let summary = try XCTUnwrap(profiles.first { $0.name == name })
            XCTAssertEqual(summary.captureCount, 12)
            XCTAssertEqual(summary.calibrationBody, .alpa12XY)
            XCTAssertNil(summary.resolvedEndStops)
        }
    }

    func testTraditionalAndProfileLCCUseTheSharedPipeline() async throws {
        let flat = try makeFlat(name: "flat.dng", exposure: 1)
        let scene = try makeFlat(name: "scene.dng", exposure: 0.5)
        let source = try PanoramaSource(url: scene, sensorOverride: .init(width: 36,height: 24,source: "Generated fixture"))
        XCTAssertNotNil(source.sensor)
        let corrected = try LCCCorrectionEngine.traditional(scene: source, flatURL: flat)
        XCTAssertNotNil(corrected.preview)
        XCTAssertTrue(try XCTUnwrap(corrected.lccState).complete)
        var calibration = try LCCCreationFrame(url: flat); calibration.shiftConfirmed = true
        let sensor = try XCTUnwrap(source.sensor)
        let profile = try LCCProfileBuilder.create(name: "Generated calibration", aperture: nil, notes: "Test fixture", frames: [calibration],
            sensorLongEdge: max(sensor.width, sensor.height), sensorShortEdge: min(sensor.width, sensor.height))
        let roundTrip = try LCCProfileCodec.decode(LCCProfileCodec.encode(profile))
        let fromProfile = try LCCCorrectionEngine.single(scene: source, profile: roundTrip, position: .zero, refine: false)
        XCTAssertEqual(fromProfile.position, .zero)
        XCTAssertEqual(fromProfile.plan.preview?.width, corrected.preview?.width)
        let context = CIContext()
        let preview = CIImage(cgImage: try XCTUnwrap(fromProfile.plan.preview))
        var sample = [Float](repeating: 0, count: 9 * 4)
        context.render(preview.transformed(by: .init(scaleX: 3 / preview.extent.width, y: 3 / preview.extent.height)),
            toBitmap: &sample, rowBytes: 3 * 16, bounds: CGRect(x: 0,y: 0,width: 3,height: 3), format: .RGBAf,
            colorSpace: PanoramaEngine.linearSpace)
        XCTAssertLessThan(abs(sample[1] - sample[4 * 4 + 1]), 0.08, "LCC should flatten the generated falloff")
    }

    @MainActor
    func testStandaloneLCCReviewsChosenFormatAndAppliesExactManualPreview() async throws {
        let flat = try makeFlat(name:"review-flat.dng",exposure:1)
        let scene = try makeFlat(name:"review-scene.dng",exposure:0.5)
        var capture = try LCCCreationFrame(url:flat)
        capture.shiftConfirmed=true
        let profile = try LCCProfileBuilder.create(name:"Standalone review test",aperture:nil,notes:"",
            frames:[capture],sensorLongEdge:36,sensorShortEdge:24)
        let profileURL = try LCCProfileStore().save(profile)
        defer { try? FileManager.default.removeItem(at:profileURL) }
        var format = LCCSensorFormat()
        format.choice = .custom; format.width=36;format.height=24
        let photo=MobilePhoto(id:"review",name:scene.lastPathComponent,url:scene,rating:0,width:0,height:0)
        let worker=engine(), workspace=MobileWorkspaceModel(engine:worker)
        let (original,geometry)=try await worker.originalLCCFrame(photo,format:format,hdr:false,cancellation:.init())
        XCTAssertEqual(geometry.frames.first?.sensor?.width,36)
        let position=CGPoint(x:0.45,y:-0.3)
        let (plan,manifest)=try await worker.correct(photo,flat:nil,profileID:profile.id,position:position,refine:false,
            sensorFormat:format,physicalPosition:true,body:.alpa12Max,orientation:.degrees0,cancellation:.init(),progress:{_,_ in})
        try LCCCorrectionEngine.validatePreview(plan)
        let frame=try await worker.frame(plan,hdr:false)
        XCTAssertEqual(original.image.width,frame.image.width)
        XCTAssertNil(workspace.plan)
        workspace.acceptLCCPreview(plan,manifest:manifest,frame:frame)
        XCTAssertEqual(workspace.plan?.lccState?.offsetMM,CGPoint(x:-0.45,y:0.3))
        XCTAssertTrue(workspace.frame?.image === frame.image)
        XCTAssertFalse(workspace.showGrid)
    }

    func testLCCCoverageCropUpdatesPreviewExportAndCanBeRemoved() async throws {
        let flat = try makeFlat(name: "crop-flat.dng", exposure: 1)
        let scene = try makeFlat(name: "crop-scene.dng", exposure: 0.5)
        let sensor = SensorSize(width: 36,height: 24,source: "Generated fixture")
        let source = try PanoramaSource(url: scene,sensorOverride: sensor)
        var calibration = try LCCCreationFrame(url: flat); calibration.shiftConfirmed = true
        let profile = try LCCProfileBuilder.create(name: "Coverage crop test", aperture: nil, notes: "Generated test fixture", frames: [calibration],
            sensorLongEdge: 36,sensorShortEdge: 24)
        let profileURL = try LCCProfileStore().save(profile)
        defer { try? FileManager.default.removeItem(at: profileURL) }
        let engine = engine(), base = try PanoramaEngine().singlePhoto(source)
        // Move the photo beyond the calibration's measured footprint to require a real crop.
        let cropped = try await engine.correctPanorama(base,profileID: profile.id,offset: CGPoint(x: 8,y: 0),
            body: .alpa12Max,orientation: .degrees0,cropToCoverage: true,cancellation: .init(),progress: { _,_ in })
        let state = try XCTUnwrap(cropped.lccState), rect = try XCTUnwrap(state.cropRect)
        XCTAssertFalse(state.complete)
        XCTAssertEqual(rect,state.suggestedCropRect)
        XCTAssertGreaterThan(rect.width,0); XCTAssertLessThan(rect.width,base.size.width)
        XCTAssertEqual(cropped.outputSize,rect.size)
        XCTAssertEqual(try XCTUnwrap(cropped.preview).width,Int(rect.width))
        let uncropped = try await engine.setLCCCrop(cropped,enabled: false,cancellation: .init())
        XCTAssertNil(uncropped.lccState?.cropRect)
        XCTAssertEqual(uncropped.outputSize,base.size)
        XCTAssertEqual(uncropped.lccState?.offsetMM,state.offsetMM)
        XCTAssertEqual(uncropped.lccState?.profileID,state.profileID)
        let restored = try await engine.setLCCCrop(uncropped,enabled: true,cancellation: .init())
        XCTAssertEqual(restored.lccState?.cropRect,rect)
        var settings = MobileExportSettings(); settings.format = "dng"; settings.longEdge = 2048
        let output = try await engine.export(photo: nil,edit: .neutral,plan: restored,manifest: nil,settings: settings,
            cancellation: .init(),progress: { _,_ in })
        XCTAssertEqual(try PanoramaSource(url: output).size,rect.size)
        let manifest = try XCTUnwrap(PanoramaManifest.read(from: output))
        XCTAssertTrue(manifest.correctionApplied)
        XCTAssertEqual(manifest.crop.minX,rect.minX/base.size.width,accuracy: 1e-8)
        XCTAssertEqual(manifest.crop.width,rect.width/base.size.width,accuracy: 1e-8)
    }

    func testOptionalRealRAWWorkflow() async throws {
        let inputs = FileManager.default.urls(for: .documentDirectory,in: .userDomainMask)[0].appendingPathComponent("ValidationInputs")
        let bundled = MobileSamples.boston
        let urls = (bundled.isEmpty ? ((try? FileManager.default.contentsOfDirectory(at: inputs,includingPropertiesForKeys: nil)) ?? []) : bundled)
            .filter { ["3fr","dng"].contains($0.pathExtension.lowercased()) }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard urls.count >= 2 else { throw XCTSkip("No optional RAW fixtures supplied; use a local Boston sample build or Documents/ValidationInputs.") }
        let engine = engine()
        let photos = urls.enumerated().map { MobilePhoto(id: "real-\($0.offset)",name: $0.element.lastPathComponent,
            url: $0.element,rating: 0,width: 0,height: 0) }
        let preview = try await engine.frame(photos[0],edit: .neutral,hdr: true,edge: 1200)
        XCTAssertGreaterThan(preview.image.width,100)
        let plan = try await engine.analyze(photos,options: .init(),positions: [:],sensor: nil,cancellation: .init(),
                                           progress: { text,_ in print("RAW ALIGN",text) })
        XCTAssertEqual(plan.sources.count,photos.count)
        _ = try await engine.profiles()
        let corrected = try await engine.correctPanorama(plan,profileID: LCCLensProfile.builtInID,offset: nil,
            body: .alpa12Max,orientation: .degrees0,cancellation: .init(),progress: { text,_ in print("RAW LCC",text) })
        XCTAssertNotNil(corrected.lccState)
        var settings = MobileExportSettings();settings.format = "dng";settings.longEdge = 6000
        let output = try await engine.export(photo: nil,edit: .neutral,plan: corrected,manifest: nil,settings: settings,
                                            cancellation: .init(),progress: { text,_ in print("RAW EXPORT",text) })
        XCTAssertTrue(try XCTUnwrap(PanoramaManifest.read(from: output)).correctionApplied)
        let validation = inputs.deletingLastPathComponent().appendingPathComponent("ValidationOutputs",isDirectory: true)
        try FileManager.default.createDirectory(at: validation,withIntermediateDirectories: true)
        let saved = validation.appendingPathComponent("Boston-6000.dng")
        try? FileManager.default.removeItem(at: saved)
        try FileManager.default.copyItem(at: output,to: saved)
        print("REAL ORIGINS",plan.origins,"gains",plan.gains,"MASK",plan.maskWidth,plan.maskHeight)
        let scene = try PanoramaEngine().renderComposite(corrected,outputLongEdge: 6000)
        let context = CIContext()
        try context.writePNGRepresentation(of: scene.applyingFilter("CIExposureAdjust",parameters: ["inputEV": -1]),to: validation.appendingPathComponent("Boston-before-DNG.png"),format: .RGBA8,colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        let uncorrected = try PanoramaEngine().renderComposite(plan,outputLongEdge: 6000)
        try context.writePNGRepresentation(of: uncorrected.applyingFilter("CIExposureAdjust",parameters: ["inputEV": -1]),to: validation.appendingPathComponent("Boston-no-LCC.png"),format: .RGBA8,colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        let exportedPreview = try await engine.frame(MobilePhoto(id: "export",name: "export",url: output,rating: 0,width: 0,height: 0),edit: .neutral,hdr: false,edge: 6000)
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(validation.appendingPathComponent("Boston-6000-preview.png") as CFURL,"public.png" as CFString,1,nil))
        CGImageDestinationAddImage(destination,exportedPreview.image,nil); XCTAssertTrue(CGImageDestinationFinalize(destination))
        print("REAL RAW SUCCESS",plan.size,output.lastPathComponent)
    }

    func testPerspectiveModeFitsWarpAndPreservesCaptureModel() async throws {
        let urls = try MobileSamples.create(in: folder.appendingPathComponent("perspective"))
        let input = try XCTUnwrap(CIImage(contentsOf: urls[1]))
        let warped = input.applyingFilter("CIPerspectiveTransform", parameters: [
            "inputTopLeft": CIVector(x: 0,y: 512), "inputTopRight": CIVector(x: 768,y: 498),
            "inputBottomLeft": CIVector(x: 12,y: 4), "inputBottomRight": CIVector(x: 756,y: 0)])
        let context = CIContext()
        let raster = try XCTUnwrap(context.createCGImage(warped, from: CGRect(x: 0,y: 0,width: 768,height: 512)))
        let output = folder.appendingPathComponent("perspective.tiff")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(output as CFURL,"public.tiff" as CFString,1,nil))
        CGImageDestinationAddImage(destination,raster,nil); XCTAssertTrue(CGImageDestinationFinalize(destination))
        let photos = [urls[0],output].enumerated().map { MobilePhoto(id: "perspective-\($0.offset)",name: $0.element.lastPathComponent,url: $0.element,rating: 0,width: 768,height: 512) }
        let plan = try await engine().analyze(photos,options: .init(),positions: [:],sensor: nil,
            registrationMode: .perspective,cancellation: .init(),progress: { _,_ in })
        XCTAssertEqual(plan.registrationMode,.perspective)
        let warps = try XCTUnwrap(plan.warps)
        XCTAssertEqual(warps.count,2)
        XCTAssertGreaterThan(abs(warps[1].values[1]) + abs(warps[1].values[3]),0.001)
        let packet = try PanoramaManifest(plan: plan).encoded()
        let manifest = try JSONDecoder().decode(PanoramaManifest.self,from: packet)
        XCTAssertEqual(manifest.registrationMode,.perspective)
        XCTAssertEqual(manifest.projection,"projective")
        let profile = try LCCProfileStore().load(LCCLensProfile.builtInID)
        XCTAssertThrowsError(try LCCCorrectionEngine.postProcess(scene: plan.sources[0],manifest: manifest,profile: profile)) {
            XCTAssertTrue($0.localizedDescription.contains("before perspective stitching"))
        }
    }

    func testShiftDraggingUsesPhysicalScaleAndCameraTravel() {
        let travel = PanoramaCameraBody.alpa12Max.travel(at: .degrees0)
        let moved = travel.dragged(.zero, translation: CGSize(width: 20,height: -10), pointsPerMM: 2)
        XCTAssertEqual(moved.x, 10); XCTAssertEqual(moved.y, 5)
        let clamped = travel.dragged(moved, translation: CGSize(width: 1000,height: -1000), pointsPerMM: 2)
        XCTAssertEqual(clamped, CGPoint(x: 18,y: 25))
        let rotated = PanoramaCameraBody.alpa12STC.travel(at: .degrees90)
        let vertical = rotated.dragged(.zero, translation: CGSize(width: 20,height: -20), pointsPerMM: 2)
        XCTAssertEqual(vertical.x, 0); XCTAssertEqual(vertical.y, 10)
    }

    func testLargeLinearDNGHasContinuousTileBoundaries() throws {
        let width = 6000, height = 773
        let gradient = try XCTUnwrap(CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0,y: 0), "inputPoint1": CIVector(x: CGFloat(width),y: CGFloat(height)),
            "inputColor0": CIColor(red: 0.2,green: 0.3,blue: 0.4),
            "inputColor1": CIColor(red: 0.6,green: 0.7,blue: 0.8)
        ])?.outputImage).cropped(to: CGRect(x: 0,y: 0,width: width,height: height))
        // Model the partial coverage seen at RAW/resampling joins in the real Boston panorama.
        // These lines deliberately do not follow the 256-pixel DNG tile lattice.
        let gray = CIImage(color: CIColor(red: 0.8,green: 0.8,blue: 0.8))
        var coverage = CIImage(color: .white).cropped(to: gradient.extent)
        for x in stride(from: 619,to: width,by: 619) {
            coverage = gray.cropped(to: CGRect(x: x,y: 0,width: 4,height: height)).composited(over: coverage)
        }
        coverage = gray.cropped(to: CGRect(x: 0,y: 301,width: width,height: 3)).composited(over: coverage)
        let image = gradient.applyingFilter("CIBlendWithMask",parameters: ["inputBackgroundImage": CIImage(color: .clear),"inputMaskImage": coverage])
            .cropped(to: gradient.extent)
        let context = CIContext(options: [.workingColorSpace: PanoramaEngine.linearSpace])
        let url = folder.appendingPathComponent("continuous-6000.dng")
        try LinearDNGWriter.write(image: image,context: context,to: url)
        let raw = try XCTUnwrap(CIRAWFilter(imageURL: url))
        raw.boostAmount = 0; raw.isGamutMappingEnabled = false; raw.sharpnessAmount = 0
        raw.isLensCorrectionEnabled = false
        let decoded = try XCTUnwrap(raw.outputImage)
        XCTAssertEqual(decoded.extent.size,CGSize(width: width,height: height))
        var values = [Float](repeating: 0,count: width * height * 4)
        context.render(decoded,toBitmap: &values,rowBytes: width * 16,bounds: decoded.extent,
            format: .RGBAf,colorSpace: PanoramaEngine.linearSpace)
        var minimum: Float = 1, maximumBoundaryJump: Float = 0
        for y in 4..<(height-4) { for x in 4..<(width-4) {
            let p = (y*width+x)*4
            minimum = min(minimum,values[p],values[p+1],values[p+2])
            for c in 0..<3 {
                maximumBoundaryJump = max(maximumBoundaryJump,abs(values[p+c]-values[p-4+c]),abs(values[p+c]-values[p-width*4+c]))
            }
        }}
        XCTAssertGreaterThan(minimum,0.025,"No dark grid inside a smooth image")
        XCTAssertLessThan(maximumBoundaryJump,0.015,"Lossless DNG tiles must join continuously")
    }

    func testHDRPreviewPreservesHighlightsAndDeclaresHeadroom() async throws {
        let engine = engine(), urls = try MobileSamples.create(in: folder.appendingPathComponent("hdr"))
        let photo = MobilePhoto(id: "hdr",name: "HDR",url: urls[0],rating: 0,width: 768,height: 512)
        var edit = EditModel.neutral; edit.light.exposure = 3
        let hdr = try await engine.frame(photo,edit: edit,hdr: true,edge: 320)
        let sdr = try await engine.frame(photo,edit: edit,hdr: false,edge: 320)
        func maximum(_ cg: CGImage) -> Float {
            let image = CIImage(cgImage: cg), context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!])
            let maxImage = image.applyingFilter("CIAreaMaximum",parameters: ["inputExtent": CIVector(cgRect: image.extent)])
            var sample = [Float](repeating: 0,count: 4)
            context.render(maxImage,toBitmap: &sample,rowBytes: 16,bounds: CGRect(x: 0,y: 0,width: 1,height: 1),
                format: .RGBAf,colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3))
            return max(sample[0],sample[1],sample[2])
        }
        XCTAssertGreaterThan(maximum(hdr.image),1.2)
        XCTAssertLessThanOrEqual(maximum(sdr.image),1.001)
        XCTAssertNotEqual(hdr.histogram?.binsDigest(),sdr.histogram?.binsDigest())
        XCTAssertGreaterThan(hdr.image.contentHeadroom,1,"UIKit needs declared headroom for HDR presentation")
        var film = edit
        film.film = .init(stock: .rdpIII, exposure: 1, mtf: true, grain: true, format: .aps)
        let filmHDR = try await engine.frame(photo, edit: film, hdr: true, edge: 512)
        let filmSDR = try await engine.frame(photo, edit: film, hdr: false, edge: 512)
        XCTAssertGreaterThan(maximum(filmHDR.image), 1.2)
        XCTAssertGreaterThan(filmHDR.image.contentHeadroom, 1)
        XCTAssertGreaterThan(try XCTUnwrap(filmHDR.histogram).luma.hdrTotal, 0)
        XCTAssertLessThanOrEqual(maximum(filmSDR.image), 1.001)
        await MainActor.run {
            print("SCREEN EDR",UIScreen.main.currentEDRHeadroom,UIScreen.main.potentialEDRHeadroom)
            let view = MobilePreviewSurface(); view.present(hdr.image,hdr: true)
            XCTAssertTrue((view.layer.contents as! CGImage) === hdr.image)
            if #available(iOS 26.0, *) { XCTAssertEqual(view.layer.preferredDynamicRange,.high) }
            else { XCTAssertTrue(view.layer.wantsExtendedDynamicRangeContent) }
            view.present(sdr.image,hdr: false)
            if #available(iOS 26.0, *) { XCTAssertEqual(view.layer.preferredDynamicRange,.standard) }
            else { XCTAssertFalse(view.layer.wantsExtendedDynamicRangeContent) }
        }
        var history = EditHistory(baseline: .neutral); history.commit(edit,label: "HDR",coalesce: false)
        _ = try await engine.importPhotos([photo.url],skipDuplicates: true,progress: { _,_ in })
        let importedPhotos = try await engine.photos()
        let imported = try XCTUnwrap(importedPhotos.first)
        try await engine.save(edit,history: history,id: imported.id)
        let thumb = try await engine.thumbnail(imported,hdr: true)
        let cached = try await self.engine().thumbnail(imported,hdr: true)
        XCTAssertEqual(cached.image.contentHeadroom,thumb.image.contentHeadroom)
        XCTAssertGreaterThan(maximum(cached.image),1.2,"Persisted thumbnails must keep HDR samples")
        XCTAssertEqual(cached.histogram,thumb.histogram)
        let cacheURLs = try FileManager.default.contentsOfDirectory(at: folder.appendingPathComponent("Test.photonslibrary/MobilePreviews"),includingPropertiesForKeys: nil)
        XCTAssertTrue(cacheURLs.contains { $0.pathExtension == "pair" })
    }

    func testPanoramaToneUpdatesPreviewHistogramAndExport() async throws {
        let engine = engine(), urls = try MobileSamples.create(in: folder.appendingPathComponent("tone"))
        let photos = urls.enumerated().map { MobilePhoto(id: "tone-\($0.offset)",name: $0.element.lastPathComponent,url: $0.element,rating: 0,width: 0,height: 0) }
        let plan = try await engine.analyze(photos,options: .init(),positions: [:],sensor: nil,cancellation: .init(),progress: { _,_ in })
        let baseline = try await engine.frame(plan,hdr: true)
        let tone = PanoramaToneSettings(exposureEV: 2,highlightHeadroom: 2)
        let adjusted = try await engine.adjustPanoramaTone(plan,settings: tone)
        let hdr = try await engine.frame(adjusted,hdr: true), sdr = try await engine.frame(adjusted,hdr: false)
        XCTAssertNotEqual(hdr.histogram?.binsDigest(),baseline.histogram?.binsDigest())
        XCTAssertNotEqual(hdr.histogram?.binsDigest(),sdr.histogram?.binsDigest())
        XCTAssertGreaterThan(hdr.image.contentHeadroom,1)
        XCTAssertLessThanOrEqual(hdr.image.contentHeadroom,2.01)
        XCTAssertEqual(adjusted.origins,plan.origins); XCTAssertEqual(adjusted.gains,plan.gains)
        var settings = MobileExportSettings(); settings.format = "dng"; settings.longEdge = 604
        let output = try await engine.export(photo: nil,edit: .neutral,plan: adjusted,manifest: nil,settings: settings,cancellation: .init(),progress: { _,_ in })
        XCTAssertEqual(try XCTUnwrap(PanoramaManifest.read(from: output)).tone,tone)
        let reset = try await engine.adjustPanoramaTone(adjusted,settings: .panoramaDefault)
        let resetFrame = try await engine.frame(reset,hdr: true)
        XCTAssertEqual(resetFrame.histogram?.binsDigest(),baseline.histogram?.binsDigest())
    }

    func testOptionalBostonSixFrameTone() async throws {
        let inputs = FileManager.default.urls(for: .documentDirectory,in: .userDomainMask)[0].appendingPathComponent("ValidationInputs/628-633")
        let urls = (628...633).map { inputs.appendingPathComponent(String(format: "B%07d.3FR",$0)) }
        guard urls.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else { throw XCTSkip("Optional local six-frame Boston fixture") }
        let engine = engine(), photos = urls.enumerated().map { MobilePhoto(id: "six-\($0.offset)",name: $0.element.lastPathComponent,url: $0.element,rating: 0,width: 0,height: 0) }
        let plan = try await engine.analyze(photos,options: .init(),positions: [:],sensor: nil,tone: .init(),cancellation: .init(),progress: { text,_ in print("BOSTON SIX",text) })
        let before = try await engine.frame(plan,hdr: true)
        let tone = PanoramaToneSettings(exposureEV: 1,highlightHeadroom: 2)
        let adjusted = try await engine.adjustPanoramaTone(plan,settings: tone)
        let after = try await engine.frame(adjusted,hdr: true)
        XCTAssertEqual(plan.sources.count,6); XCTAssertEqual(adjusted.origins,plan.origins)
        XCTAssertNotEqual(before.histogram?.binsDigest(),after.histogram?.binsDigest())
        XCTAssertGreaterThan(after.image.contentHeadroom,1); XCTAssertLessThan(after.image.contentHeadroom,2.01)
        let outputs = inputs.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("ValidationOutputs")
        try FileManager.default.createDirectory(at: outputs,withIntermediateDirectories: true)
        for (name,frame) in [("628-before",before),("628-brighter",after)] {
            let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(outputs.appendingPathComponent("\(name).png") as CFURL,"public.png" as CFString,1,nil))
            CGImageDestinationAddImage(destination,frame.image,nil); XCTAssertTrue(CGImageDestinationFinalize(destination))
        }
        print("BOSTON SIX TONE",plan.size,before.image.contentHeadroom,after.image.contentHeadroom)
    }

    func testCancellationDoesNotCreateOutput() async throws {
        let engine = engine(), urls = try MobileSamples.create(in: folder.appendingPathComponent("samples"))
        _ = try await engine.importPhotos(urls, skipDuplicates: true, progress: { _,_ in })
        let photos = try await engine.photos(), cancellation = PanoramaCancellation(); cancellation.cancel()
        do {
            _ = try await engine.analyze(photos, options: .init(), positions: [:], sensor: nil,
                                         cancellation: cancellation, progress: { _,_ in })
            XCTFail("Cancelled alignment should throw")
        } catch { XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Exports").path)) }
    }

    private func makeFlat(name: String, exposure: Float, orientation: Int = 1) throws -> URL {
        let width = 320, height = 240
        let neutral: [Double] = [0.4,1,0.65]
        let pattern = [0,1,3,2], gains: [Float] = [0.4,1,0.65,1]
        var pixels = [Float](repeating: 0, count: width * height)
        for y in 0..<height { for x in 0..<width {
            let dx = Float(x) / Float(width-1) - 0.5, dy = Float(y) / Float(height-1) - 0.5
            let falloff = Float(0.6) * exp(-1.6 * (dx*dx + dy*dy)) * exposure
            pixels[y*width+x] = falloff * gains[pattern[(y%2)*2+x%2]]
        } }
        let mosaic = CameraMosaic(width: width,height: height,samples: pixels,pattern: pattern,orientation: orientation,
            neutral: neutral,matrix: [0.6468,-0.1899,-0.0545,-0.4526,1.2267,0.2542,-0.0388,0.1276,0.6096])
        let data = mosaic.dng().data
        let url = folder.appendingPathComponent(name)
        try data.write(to: url); return url
    }
}

extension IPadEngineTests {
    func testGridUpgradeUsesSavedEditsAndResumesOnlyPendingManagedOriginals() async throws {
        let library = folder.appendingPathComponent("Upgrade.photonslibrary")
        let old = MobileEngine(libraryURL: library, previewBuild: "0.4.5 (1)")
        let urls = try MobileSamples.create(in: folder.appendingPathComponent("imports"))
        _ = try await old.importPhotos(urls, skipDuplicates: true, progress: { _, _ in })
        let photos = try await old.photos()
        XCTAssertEqual(photos.count, 3)
        let missing = photos[0], broken = photos[1], online = photos[2]
        XCTAssertTrue(missing.url.path.hasPrefix(library.appendingPathComponent("originals").path + "/"))
        var saved = EditModel.neutral
        saved.light.exposure = 1.25
        try await old.save(saved, history: .init(baseline: saved), id: online.id)
        let first = try await old.upgradeGridPreviews()
        XCTAssertEqual(first, 0)
        let expected = try await old.thumbnail(online, hdr: false)
        let placeholder = try await old.thumbnail(missing, hdr: true)

        let parked = folder.appendingPathComponent("offline.tiff")
        try FileManager.default.moveItem(at: missing.url, to: parked)
        let original = try Data(contentsOf: broken.url)
        try Data("invalid TIFF".utf8).write(to: broken.url, options: .atomic)
        let next = MobileEngine(libraryURL: library, previewBuild: "0.4.5 (2)")
        let pending = try await next.upgradeGridPreviews()
        XCTAssertEqual(pending, 2)
        let offline = try await next.thumbnail(missing, hdr: true)
        XCTAssertTrue(offline.offlinePlaceholder)
        XCTAssertEqual(offline.image.dataProvider?.data, placeholder.image.dataProvider?.data)
        try await next.save(saved, history: .init(baseline: saved), id: missing.id)
        do {
            _ = try await next.thumbnail(missing, hdr: true)
            XCTFail("An offline photo must not display an earlier edit")
        } catch {}
        try await next.save(.neutral, history: .init(baseline: .neutral), id: missing.id)
        let upgraded = try await next.thumbnail(online, hdr: false)
        XCTAssertEqual(upgraded.histogram, expected.histogram)
        let count = await next.renderCount
        XCTAssertEqual(count, 1, "The changed build should develop only the readable photo, once with its saved edit")
        do {
            _ = try await next.thumbnail(broken, hdr: false)
            XCTFail("A readable but undecodable original must not accept stale pixels")
        } catch {}

        // Simulate LRU eviction of the finished item during a large, incomplete pass.
        let slot = "grid-" + KeyBuilder.digest(ofBytes: Data(online.id.utf8)) + ".pair"
        try FileManager.default.removeItem(at: library.appendingPathComponent("MobilePreviews").appendingPathComponent(slot))
        try FileManager.default.moveItem(at: parked, to: missing.url)
        try original.write(to: broken.url, options: .atomic)
        let resumed = MobileEngine(libraryURL: library, previewBuild: "0.4.5 (2)")
        let remaining = try await resumed.upgradeGridPreviews()
        let restored = try await resumed.thumbnail(missing, hdr: true)
        let resumedCount = await resumed.renderCount
        XCTAssertEqual(remaining, 0)
        XCTAssertFalse(restored.offlinePlaceholder)
        XCTAssertEqual(resumedCount, 2)

        let same = MobileEngine(libraryURL: library, previewBuild: "0.4.5 (2)")
        try await same.upgradeGridPreviews()
        let repeatCount = await same.renderCount
        XCTAssertEqual(repeatCount, 0)
        let changed = MobileEngine(libraryURL: library, previewBuild: "0.4.6 (2)")
        try await changed.upgradeGridPreviews()
        let versionCount = await changed.renderCount
        XCTAssertEqual(versionCount, 3)
    }

    func testGridUpgradeKeepsProgressLocalAndRetriesFailedDiskWrites() async throws {
        let originals = try MobileSamples.create(in: folder.appendingPathComponent("inputs"))
        for name in ["A", "B"] {
            let library = folder.appendingPathComponent(name + ".photonslibrary")
            let worker = MobileEngine(libraryURL: library, previewBuild: "0.4.5 (2)")
            _ = try await worker.importPhotos([originals[0]], skipDuplicates: true, progress: { _, _ in })
            let photos = try await worker.photos()
            let photo = try XCTUnwrap(photos.first)
            let directory = library.appendingPathComponent("MobilePreviews")
            try Data("blocked".utf8).write(to: directory)
            _ = try await worker.thumbnail(photo, hdr: false) // Still usable in memory.
            let pending = try await worker.upgradeGridPreviews()
            XCTAssertEqual(pending, 1)
            try FileManager.default.removeItem(at: directory)
            let remaining = try await worker.upgradeGridPreviews()
            XCTAssertEqual(remaining, 0)
            let reopened = MobileEngine(libraryURL: library, previewBuild: "0.4.5 (2)")
            _ = try await reopened.thumbnail(photo, hdr: true)
            let count = await reopened.renderCount
            XCTAssertEqual(count, 0)
        }
    }
}
