import XCTest
@testable import PhotonsWorkspaceUI

final class PhotonsSubscriptionTests: XCTestCase {
    func testMac045OpenExportsRequireAMatchingApprovedMarker() {
        var info: [String: Any] = ["CFBundleShortVersionString": "0.4.5", "CFBundleVersion": "1"]
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        info["PhotonsOpenTestFlight"] = "0.4.5-1"
        #if os(macOS)
        XCTAssertFalse(PhotonsBilling.subscriptionsEnabled(in: info))
        #else
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        #endif
        info["CFBundleVersion"] = "2"
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        info["PhotonsOpenTestFlight"] = "0.4.5-2"
        #if os(macOS)
        XCTAssertFalse(PhotonsBilling.subscriptionsEnabled(in: info))
        #else
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        #endif
        info["CFBundleVersion"] = "3"
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        info["PhotonsOpenTestFlight"] = "0.4.5-3"
        XCTAssertFalse(PhotonsBilling.subscriptionsEnabled(in: info))
        info["CFBundleVersion"] = "4"
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        info["PhotonsOpenTestFlight"] = "0.4.5-4"
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
    }

    func test045BuildFourRequiresAnApprovedBundleAndMatchingMarker() {
        var info: [String: Any] = ["CFBundleIdentifier": "com.nousresearch.photons",
                                   "CFBundleShortVersionString": "0.4.5", "CFBundleVersion": "4"]
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        info["PhotonsOpenTestFlight"] = "0.4.5-3"
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        info["PhotonsOpenTestFlight"] = "0.4.5-4"
        #if os(macOS)
        XCTAssertFalse(PhotonsBilling.subscriptionsEnabled(in: info))
        #else
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        #endif
        info["CFBundleIdentifier"] = "com.leoaokma.photons"
        XCTAssertFalse(PhotonsBilling.subscriptionsEnabled(in: info))
        info.removeValue(forKey: "PhotonsOpenTestFlight")
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        info["PhotonsOpenTestFlight"] = "0.4.5-4"
        info["CFBundleIdentifier"] = "com.leoaokma.photons.ipad-preview"
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        info["CFBundleIdentifier"] = "com.leoaokma.photons"
        info["CFBundleVersion"] = "5"
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        info["PhotonsOpenTestFlight"] = "0.4.5-5"
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
    }

    func test045BuildSevenOnlyOpensExplicitlyMarkedStudioArchives() {
        var info: [String: Any] = ["CFBundleIdentifier": "com.leoaokma.photons",
                                   "CFBundleShortVersionString": "0.4.5", "CFBundleVersion": "7"]
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        info["PhotonsOpenTestFlight"] = "0.4.5-7"
        XCTAssertFalse(PhotonsBilling.subscriptionsEnabled(in: info))
        for bundle in ["com.nousresearch.photons", "com.leoaokma.photons.ipad-preview"] {
            info["CFBundleIdentifier"] = bundle
            XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        }
        info["CFBundleIdentifier"] = "com.leoaokma.photons"
        info["CFBundleVersion"] = "8"
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        info["PhotonsOpenTestFlight"] = "0.4.5-8"
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
    }

    func test045BuildSixRequiresExplicitlyMarkedStudioOrMacLocal() {
        var info: [String: Any] = ["CFBundleIdentifier": "com.leoaokma.photons",
                                   "CFBundleShortVersionString": "0.4.5", "CFBundleVersion": "6"]
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        info["PhotonsOpenTestFlight"] = "0.4.5-4"
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        info["PhotonsOpenTestFlight"] = "0.4.5-6"
        XCTAssertFalse(PhotonsBilling.subscriptionsEnabled(in: info))
        info["CFBundleIdentifier"] = "com.leoaokma.photons.ipad-preview"
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        info["CFBundleIdentifier"] = "com.nousresearch.photons"
        #if os(macOS)
        XCTAssertFalse(PhotonsBilling.subscriptionsEnabled(in: info))
        #else
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        #endif
        info.removeValue(forKey: "PhotonsOpenTestFlight")
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        info["PhotonsOpenTestFlight"] = "0.4.5-6"
        info["CFBundleIdentifier"] = "com.leoaokma.photons"
        info["CFBundleVersion"] = "7"
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
    }

    func test045BuildFiveRetainsOnlyExplicitMacLocalConfiguration() {
        var info: [String: Any] = ["CFBundleIdentifier": "com.nousresearch.photons",
                                   "CFBundleShortVersionString": "0.4.5", "CFBundleVersion": "5"]
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        info["PhotonsOpenTestFlight"] = "0.4.5-4"
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        info["PhotonsOpenTestFlight"] = "0.4.5-5"
        #if os(macOS)
        XCTAssertFalse(PhotonsBilling.subscriptionsEnabled(in: info))
        #else
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        #endif
        info["CFBundleIdentifier"] = "com.leoaokma.photons"
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
    }

    func testMacIIQBetaRequiresMatchingBuildTwoMarker() {
        var info: [String: Any] = ["CFBundleShortVersionString": "0.4.4", "CFBundleVersion": "2"]
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        info["PhotonsOpenTestFlight"] = "0.4.4-1"
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        info["PhotonsOpenTestFlight"] = "0.4.4-2"
        #if os(macOS)
        XCTAssertFalse(PhotonsBilling.subscriptionsEnabled(in: info))
        #else
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        #endif
        info["CFBundleVersion"] = "3"
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
    }

    func testOnlyExplicitlyMarkedBetaAllowsOpenExports() {
        var info: [String: Any] = ["CFBundleShortVersionString": "0.4.4", "CFBundleVersion": "1"]
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        info["PhotonsOpenTestFlight"] = ""
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        info["PhotonsOpenTestFlight"] = "0.4.4-1"
        XCTAssertFalse(PhotonsBilling.subscriptionsEnabled(in: info))
        info["CFBundleVersion"] = "3"
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        info["PhotonsOpenTestFlight"] = "0.4.4-3"
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
        info["CFBundleShortVersionString"] = "0.4.5"
        info["CFBundleVersion"] = "1"
        info["PhotonsOpenTestFlight"] = "0.4.4-1"
        XCTAssertTrue(PhotonsBilling.subscriptionsEnabled(in: info))
    }

    @MainActor
    func testOpenBetaRunsEachExportWithoutReadingStoreKit() {
        let gate = PhotoExportAuthorization(subscriptionsEnabled: false) {
            XCTFail("The open beta must never wait on the store")
            return .preview
        }
        var count = 0
        for operation in [PhotoExportOperation.standard, .slices, .lcc, .panorama] {
            gate.request(operation) { count += 1 }
            XCTAssertFalse(gate.busy)
            XCTAssertNil(gate.check)
        }
        XCTAssertEqual(count, 4)
    }

    func testCatalogHasFourDistinctProductsAndOnlyOmniCanExportComposites() {
        let catalog = PhotonsTier.offerings(for: .basic)
        XCTAssertEqual(Set(catalog).count, 4)
        XCTAssertEqual(PhotonsTier.offerings(for: .omni), PhotonsTier.omni.productIDs)
        XCTAssertEqual(PhotonsTier.basic.productIDs.map { PhotonsTier.tier(for: $0) }, [.basic, .basic])
        XCTAssertEqual(PhotonsTier.omni.productIDs.map { PhotonsTier.tier(for: $0) }, [.omni, .omni])
        XCTAssertLessThan(PhotonsTier.preview, .basic)
        XCTAssertLessThan(PhotonsTier.basic, .omni)
    }

    func testUnknownRevokedAndReplacedProductsNeverGrantAccess() {
        for id in PhotonsTier.offerings(for: .basic) {
            XCTAssertEqual(SubscriptionEntitlement(productID: id, revoked: true, upgraded: false).tier, .preview)
            XCTAssertEqual(SubscriptionEntitlement(productID: id, revoked: false, upgraded: true).tier, .preview)
        }
        XCTAssertEqual(SubscriptionEntitlement(productID: "other.omni", revoked: false, upgraded: false).tier, .preview)
    }
}

extension PhotonsSubscriptionTests {
    @MainActor
    func testAllExportRoutesRequireTheirTierAndResumeOnlyAfterDismissal() async {
        for tier in [PhotonsTier.preview, .basic, .omni] {
            for operation in [PhotoExportOperation.standard, .slices, .lcc, .panorama] {
                let expected: PhotonsTier = operation == .standard || operation == .slices ? .basic : .omni
                XCTAssertEqual(operation.requirement, expected)
                let gate = PhotoExportAuthorization { tier }
                var count = 0
                gate.request(operation) { count += 1 }
                gate.request(operation) { XCTFail("A double click must not replace the request") }
                await gate.check?.value
                XCTAssertEqual(count, tier >= expected ? 1 : 0)
                if tier < expected {
                    gate.closePlans(true)
                    XCTAssertEqual(count, 0)
                    gate.didDismiss()
                    gate.didDismiss()
                }
                XCTAssertEqual(count, 1)
                XCTAssertFalse(gate.busy)
            }
        }
    }

    @MainActor
    func testCancellationAndLateApprovalDoNotWritePhotos() async {
        let gate = PhotoExportAuthorization { .preview }
        gate.request(.panorama) { XCTFail("Unexpected export after cancellation") }
        await gate.check?.value
        gate.closePlans(false)
        gate.closePlans(true)
        gate.didDismiss()
        XCTAssertFalse(gate.busy)
        let immediate = PhotoExportAuthorization { .omni }
        immediate.request(.lcc) { XCTFail("The export form has closed") }
        let check = immediate.check
        immediate.finish(false)
        await check?.value
        XCTAssertFalse(immediate.busy)
    }
}
