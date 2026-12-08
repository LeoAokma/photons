import SwiftUI
import PhotonsLocalization
import PhotonsPanorama

@MainActor
public final class LCCBackReview: ObservableObject {
    @Published public var isPresented = false
    public private(set) var approved: LCCBackConfirmation?
    private(set) var pending: LCCBackConfirmation?
    private var resume: (() -> Void)?
    private var abandon: (() -> Void)?
    public init() {}

    public func requiresDecision(_ request: LCCBackConfirmation?, resume: @escaping () -> Void,
                                 cancel: @escaping () -> Void = {}) -> Bool {
        guard let request else { reset(); return false }
        guard approved != request else { return false }
        approved = nil
        pending = request
        self.resume = resume
        abandon = cancel
        isPresented = true
        return true
    }

    public func reset() {
        approved = nil
        pending = nil
        resume = nil
        abandon = nil
        isPresented = false
    }

    public func respond(continueCorrection: Bool) {
        let decision = pending
        let action = continueCorrection ? resume : abandon
        reset()
        if continueCorrection { approved = decision }
        action?()
    }
}

private struct BackReviewAlert: ViewModifier {
    @ObservedObject var review: LCCBackReview
    func body(content: Content) -> some View {
        content.alert(L10n.tr("lcc.back.title"), isPresented: $review.isPresented) {
            Button(L10n.tr("lcc.back.cancel"), role: .cancel) { review.respond(continueCorrection: false) }
            Button(L10n.tr("lcc.back.continue")) { review.respond(continueCorrection: true) }
        } message: { Text(review.pending?.message ?? "") }
    }
}

public extension View {
    func lccBackReview(_ review: LCCBackReview) -> some View { modifier(BackReviewAlert(review: review)) }
}
