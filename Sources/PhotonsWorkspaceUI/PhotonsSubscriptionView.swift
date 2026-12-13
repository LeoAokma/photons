import PhotonsLocalization
import StoreKit
import SwiftUI

/// The settings entry has no pending export. An export sheet passes its required tier
/// and only continues when the user is still here and StoreKit confirms that tier.
@MainActor
public struct PhotonsSubscriptionView: View {
    private let requirement: PhotonsTier?
    private let close: (Bool) -> Void
    @ObservedObject private var store = PhotonsSubscriptions.shared
    @State private var products: [Product]?
    @State private var message: String?
    @State private var restoring = false
    @State private var closed = false
    @State private var attempt = 0

    public init(requirement: PhotonsTier? = nil, close: @escaping (Bool) -> Void) {
        self.requirement = requirement
        self.close = close
    }

    public var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text(L10n.tr("subscription.title")).font(.title2.bold())
                Spacer()
                Button(L10n.tr("subscription.close")) { finish(false) }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("subscription-close")
            }
            Text(L10n.tr("subscription.status", planName)).font(.headline)
            Text(L10n.tr("subscription.intro")).foregroundStyle(.secondary)
            Text(L10n.tr(requirement == .omni ? "subscription.omni" : "subscription.basic"))
                .fontWeight(.medium)
            if let products {
                if products.isEmpty {
                    Spacer()
                    Text(L10n.tr("subscription.unavailable")).foregroundStyle(.secondary)
                    Button(L10n.tr("subscription.retry")) { attempt += 1 }
                    Spacer()
                } else {
                    SubscriptionStoreView(subscriptions: products) { EmptyView() }
                        .storeButton(.hidden, for: .cancellation, .restorePurchases)
                        .storeButton(.visible, for: .policies)
                        .onInAppPurchaseCompletion { _, result in
                            await complete(result)
                        }
                }
            } else {
                Spacer()
                ProgressView()
                Spacer()
            }
            if let message {
                Text(message).font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 18) {
                Button(L10n.tr("subscription.restore")) { restore() }
                    .disabled(restoring)
                    .accessibilityIdentifier("subscription-restore")
                Link(L10n.tr("subscription.manage"), destination: URL(string: "https://apps.apple.com/account/subscriptions")!)
            }
        }
        .multilineTextAlignment(.center)
        .padding(20)
        .task(id: attempt) {
            products = nil
            await store.refresh()
            guard !Task.isCancelled, !resumeIfEligible() else { return }
            let ids = PhotonsTier.offerings(for: requirement ?? .basic)
            let available = (try? await Product.products(for: ids)) ?? []
            guard !Task.isCancelled else { return }
            products = ids.compactMap { id in available.first { $0.id == id && $0.type == .autoRenewable } }
        }
        .onChange(of: store.tier) { _, _ in resumeIfEligible() }
        .onDisappear { closed = true }
    }

    private var planName: String {
        switch store.tier {
        case .preview: L10n.tr("subscription.preview")
        case .basic: "Photons Basic"
        case .omni: "Photons Omni"
        }
    }

    private func finish(_ authorized: Bool) {
        guard !closed else { return }
        closed = true
        close(authorized)
    }

    @discardableResult
    private func resumeIfEligible() -> Bool {
        if let requirement, store.tier >= requirement { finish(true) }
        return closed
    }

    private func restore() {
        restoring = true
        Task {
            defer { restoring = false }
            do {
                try await store.restore()
                if !resumeIfEligible() {
                    message = L10n.tr(store.tier == .preview ? "subscription.none" : "subscription.restored")
                }
            } catch {
                message = L10n.tr("subscription.restoreFailed")
            }
        }
    }

    private func complete(_ result: Result<Product.PurchaseResult, Error>) async {
        switch result {
        case .success(.success(let verification)):
            let verified = await store.accept(verification)
            if !verified || store.tier == .preview { message = L10n.tr("subscription.failed") }
            else { resumeIfEligible() }
        case .success(.userCancelled):
            if requirement != nil { finish(false) }
        case .success(.pending):
            message = L10n.tr("subscription.pending")
        default:
            message = L10n.tr("subscription.failed")
        }
    }
}
