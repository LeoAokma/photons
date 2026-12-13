import Foundation
#if os(macOS)
import IOKit.ps
#endif

/// The preference travels with the job. The worker samples device conditions locally.
public enum DNGProcessingPolicy: String, CaseIterable, Codable, Sendable {
    case automatic, responsive, economical

    func workers(processors: Int, memory: UInt64, externalPower: Bool, lowPower: Bool,
                 thermal: ProcessInfo.ThermalState) -> Int {
        guard !lowPower, thermal != .serious, thermal != .critical else { return 1 }
        let cores = max(1, processors)
        // Leave room for the app, CI and decoded RAW buffers. Limit in-flight tile
        // buffers even on workstations with many cores or on memory-constrained iPads.
        let memoryLimit = max(1, Int(memory / (1 << 30)))
        let requested: Int
        switch self {
        case .automatic: requested = max(1, 2 * cores / 3)
        case .responsive: requested = cores
        case .economical: requested = min(2, max(1, cores / 4))
        }
        let limit = min(24, memoryLimit, requested)
        return max(1, externalPower && thermal == .nominal ? limit : limit / 2)
    }
}

/// Owned by a single export. Refresh between batches without a power query per tile.
struct DNGWorkerBudget {
    let policy: DNGProcessingPolicy
    var externalPower: () -> Bool = currentExternalPower
    private var refreshAt: TimeInterval = 0
    private var cached = 1

    init(policy: DNGProcessingPolicy, externalPower: (() -> Bool)? = nil) {
        self.policy = policy
        if let externalPower { self.externalPower = externalPower }
    }

    mutating func current() -> Int {
        let process = ProcessInfo.processInfo
        let now = process.systemUptime
        if now >= refreshAt {
            cached = policy.workers(processors: process.activeProcessorCount, memory: process.physicalMemory,
                externalPower: externalPower(), lowPower: process.isLowPowerModeEnabled, thermal: process.thermalState)
            refreshAt = now + 1
        }
        return cached
    }

    private static func currentExternalPower() -> Bool {
        #if os(macOS)
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return source as String == kIOPSACPowerValue
        #else
        // UIKit publishes battery state on the main actor, supplied by the mobile app.
        return false
        #endif
    }
}
