import Foundation
import PhotonsLocalization

/// Single-export, caller-thread progress. Use measured elapsed time and remaining
/// work at real milestones. Do not advance while a decoder or the disk is blocked.
public final class DNGExportProgress {
    private let report: (String, Double?) -> Void
    private let clock: () -> TimeInterval
    private let start: TimeInterval
    private let estimatedWrite: TimeInterval
    private var encodingStart: TimeInterval = 0
    private var last: Double = 0
    private var encodingBase: Double = 0

    public convenience init(outputPixels: Double, policy: DNGProcessingPolicy = .automatic,
                            externalPower: (@Sendable () -> Bool)? = nil,
                            report: @escaping (String, Double?) -> Void) {
        var budget = DNGWorkerBudget(policy: policy, externalPower: externalPower)
        self.init(outputPixels: outputPixels, workers: budget.current(),
                  clock: { ProcessInfo.processInfo.systemUptime }, report: report)
    }

    init(outputPixels: Double, workers: Int, clock: @escaping () -> TimeInterval,
         report: @escaping (String, Double?) -> Void) {
        self.clock = clock
        self.report = report
        start = clock()
        // Seed from full-size serial and automatic exports. Replace this estimate with
        // the current export's actual throughput as the first batches arrive.
        let megapixels = max(0, outputPixels) / 1_000_000
        estimatedWrite = 0.03 + megapixels * (0.006 + 0.14 / Double(max(1, workers)))
    }

    private func update(_ message: String, remaining: Double, ceiling: Double) {
        let elapsed = max(0, clock() - start)
        let fraction = 0.93 * elapsed / max(0.001, elapsed + remaining)
        last = max(last, min(ceiling, fraction))
        report(message, last)
    }

    public func reading(_ index: Int, total: Int) {
        // Before the first real unit completes, show activity for opaque RAW calls.
        report(L10n.tr("dng.reading", String(index + 1), String(total)), last == 0 ? nil : last)
    }

    func developing(_ index: Int, total: Int, fraction: Double, correcting: Bool = false) {
        // Preparing a CI graph does not mean it has rendered any pixels yet.
        if index == 0, fraction < 1, !correcting, last == 0 {
            report(L10n.tr("dcc5db9b7e00", "1", String(total)), nil)
            return
        }
        let completed = Double(index) + fraction
        let perFrame = (clock() - start) / max(0.01, completed)
        let remaining = perFrame * max(0, Double(total) - completed) + estimatedWrite + 0.06
        let message = correcting ? L10n.tr("dng.correcting", String(index + 1), String(total))
                                 : L10n.tr("dcc5db9b7e00", String(index + 1), String(total))
        update(message, remaining: remaining, ceiling: 0.80)
    }

    func scanning() {
        update(L10n.tr("dng.scan"), remaining: estimatedWrite + 0.06, ceiling: 0.82)
    }

    func preview() {
        update(L10n.tr("dng.preview"), remaining: estimatedWrite + 0.02, ceiling: 0.84)
    }

    func encoding() {
        encodingStart = clock()
        update(L10n.tr("dng.encoding"), remaining: estimatedWrite, ceiling: 0.86)
        encodingBase = last
    }

    func wroteTiles(_ written: Int, _ total: Int) {
        let done = Double(written) / Double(total)
        let observed = (clock() - encodingStart) / done
        // A single batch can include CI warm-up. Blend in measurements over the first 15%.
        let weight = min(1, done / 0.15)
        let estimate = estimatedWrite * (1 - weight) + observed * weight
        // Warm-up or a power change can increase the ETA. Keep credit for the
        // actual tiles already written while the estimate catches up.
        last = max(last, encodingBase + (0.92 - encodingBase) * done * 0.75)
        update(L10n.tr("726b933bf36a", String(written), String(total)),
               remaining: (1 - done) * estimate, ceiling: 0.92)
    }

    func syncing() { report(L10n.tr("dng.sync"), 0.93) }
    func saved() { report(L10n.tr("dng.finalize"), 0.94) }
}
