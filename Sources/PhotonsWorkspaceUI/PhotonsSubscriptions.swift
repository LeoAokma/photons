import Combine
import Foundation
import StoreKit

/// Opt in only when signing the specified public beta. No runtime setting, receipt
/// filename or StoreKit failure can switch a normal build into the open beta.
public enum PhotonsBilling {
    public static let enabled = subscriptionsEnabled(in: Bundle.main.infoDictionary ?? [:])

    static func subscriptionsEnabled(in info: [String: Any]) -> Bool {
        guard let marker = info["PhotonsOpenTestFlight"] as? String,
              let version = info["CFBundleShortVersionString"] as? String,
              let build = info["CFBundleVersion"] as? String,
              marker == "\(version)-\(build)" else { return true }
        #if os(macOS)
        if marker == "0.4.5-4" || marker == "0.4.5-5" || marker == "0.4.5-6",
           info["CFBundleIdentifier"] as? String == "com.nousresearch.photons" {
            return false
        }
        if marker == "0.4.4-2" || marker == "0.4.5-1" || marker == "0.4.5-2" { return false }
        #endif
        if marker == "0.4.5-4" || marker == "0.4.5-6" || marker == "0.4.5-7" {
            return info["CFBundleIdentifier"] as? String != "com.leoaokma.photons"
        }
        return marker != "0.4.4-1" && marker != "0.4.5-3"
    }

    public static var omniSuffix: String { enabled ? " · Omni" : "" }
}

public enum PhotonsTier: Int, Comparable, Sendable {
    case preview, basic, omni

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    public var productIDs: [String] {
        switch self {
        case .preview: return []
        case .basic: return ["com.leoaokma.photons.basic.monthly", "com.leoaokma.photons.basic.yearly"]
        case .omni: return ["com.leoaokma.photons.omni.monthly", "com.leoaokma.photons.omni.yearly"]
        }
    }

    public static func tier(for productID: String) -> Self? {
        [Self.basic, .omni].first { $0.productIDs.contains(productID) }
    }

    public static func offerings(for requirement: Self) -> [String] {
        requirement == .omni ? omni.productIDs : basic.productIDs + omni.productIDs
    }
}

/// Only verified transactions from StoreKit's current entitlements enter this projection.
/// StoreKit includes billing grace and excludes expired and revoked purchases, even on restore.
struct SubscriptionEntitlement {
    let productID: String
    let revoked: Bool
    let upgraded: Bool

    var tier: PhotonsTier {
        guard !revoked, !upgraded else { return .preview }
        return PhotonsTier.tier(for: productID) ?? .preview
    }
}

@MainActor
public final class PhotonsSubscriptions: ObservableObject {
    public static let shared = PhotonsSubscriptions()
    @Published public private(set) var tier: PhotonsTier = .preview
    private var listener: Task<Void, Never>?
    private var lookup: Task<PhotonsTier, Never>?
    private var needsAnotherRead = false

    private init() {}

    public func start() {
        guard PhotonsBilling.enabled, listener == nil else { return }
        listener = Task {
            for await update in Transaction.updates {
                await accept(update)
            }
        }
        Task { await refresh() }
    }

    // Consult Apple's on-device transaction history on each export. Catalog availability
    // and network errors when loading prices do not determine an existing subscriber's access.
    @discardableResult
    public func refresh() async -> PhotonsTier {
        guard PhotonsBilling.enabled else { return .preview }
        if let lookup {
            needsAnotherRead = true
            return await lookup.value
        }
        let task = Task {
            var highest: PhotonsTier
            repeat {
                needsAnotherRead = false
                highest = .preview
                for await result in Transaction.currentEntitlements {
                    guard case .verified(let transaction) = result else { continue }
                    let entitlement = SubscriptionEntitlement(productID: transaction.productID,
                        revoked: transaction.revocationDate != nil, upgraded: transaction.isUpgraded)
                    highest = max(highest, entitlement.tier)
                }
                // A newer transaction may have arrived while iterating the previous snapshot.
            } while needsAnotherRead
            tier = highest
            lookup = nil
            return highest
        }
        lookup = task
        return await task.value
    }

    @discardableResult
    public func accept(_ result: VerificationResult<Transaction>) async -> Bool {
        guard case .verified(let transaction) = result,
              PhotonsTier.tier(for: transaction.productID) != nil else { return false }
        await refresh()
        await transaction.finish()
        return true
    }

    public func restore() async throws {
        guard PhotonsBilling.enabled else { return }
        try await AppStore.sync()
        await refresh()
    }
}
