import SwiftUI

/// The operation determines access independently of file format, resolution and metadata.
public enum PhotoExportOperation {
    case standard, slices, lcc, panorama

    public var requirement: PhotonsTier {
        switch self {
        case .standard, .slices: .basic
        case .lcc, .panorama: .omni
        }
    }
}

/// Owned by one export form. A cancelled sheet must never restart an old export, even
/// if a purchase completes later in another window or on a different device.
@MainActor
public final class PhotoExportAuthorization: ObservableObject {
    @Published public private(set) var busy = false
    @Published fileprivate var showingPlans = false
    fileprivate private(set) var requirement: PhotonsTier = .basic
    private var pending: (() -> Void)?
    private(set) var check: Task<Void, Never>?
    private var approved = false
    private let subscriptionsEnabled: Bool
    private let entitlement: @MainActor () async -> PhotonsTier

    public convenience init() {
        self.init(subscriptionsEnabled: PhotonsBilling.enabled) { await PhotonsSubscriptions.shared.refresh() }
    }

    init(subscriptionsEnabled: Bool = true, entitlement: @escaping @MainActor () async -> PhotonsTier) {
        self.subscriptionsEnabled = subscriptionsEnabled
        self.entitlement = entitlement
    }

    public func request(_ operation: PhotoExportOperation, proceed: @escaping () -> Void) {
        guard !busy else { return }
        guard subscriptionsEnabled else {
            proceed()
            return
        }
        busy = true
        requirement = operation.requirement
        pending = proceed
        check = Task { [weak self, entitlement] in
            let tier = await entitlement()
            guard let self, !Task.isCancelled else { return }
            self.check = nil
            if tier >= requirement { finish(true) }
            else { showingPlans = true }
        }
    }

    func closePlans(_ authorized: Bool) {
        guard showingPlans else { return }
        approved = authorized
        showingPlans = false
    }

    func didDismiss() { finish(approved) }

    func finish(_ authorized: Bool) {
        check?.cancel()
        check = nil
        let action = pending
        pending = nil
        busy = false
        showingPlans = false
        approved = false
        if authorized { action?() }
    }
}

private struct ExportSubscriptionSheet: ViewModifier {
    @ObservedObject var authorization: PhotoExportAuthorization
    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $authorization.showingPlans, onDismiss: authorization.didDismiss) {
                PhotonsSubscriptionView(requirement: authorization.requirement, close: authorization.closePlans)
                    #if os(macOS)
                    .frame(width: 520, height: 600)
                    #endif
            }
            .onDisappear { authorization.finish(false) }
    }
}

public extension View {
    func exportSubscriptions(_ authorization: PhotoExportAuthorization) -> some View {
        modifier(ExportSubscriptionSheet(authorization: authorization))
    }
}
