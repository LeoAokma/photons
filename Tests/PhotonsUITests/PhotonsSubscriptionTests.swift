import XCTest
@testable import PhotonsWorkspaceUI

final class PhotonsSubscriptionTests: XCTestCase {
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
