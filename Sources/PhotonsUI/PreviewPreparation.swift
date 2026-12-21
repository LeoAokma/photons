import Foundation
import PhotonsCore
import PhotonsCatalog
import PhotonsLocalization
import PhotonsFileAccess

/// One background request at a time. On-screen cells join/promote the same preview request;
/// the queue also waits while editing has paused thumbnail production.
@MainActor
final class PreviewPreparation {
    let task: BackgroundTask
    private let provider: ThumbnailProvider
    var cache: ThumbnailCache { provider.cache }
    private let cacheGeneration: UInt64
    private let entries: [Asset]
    private let source: (Asset) -> URL?
    private let finish: () -> Void
    private var ticket: ThumbTicket?
    private var processed = 0
    private var failures = 0
    private let upgrade: Catalog?
    private var upgradeIDs: [String] = []
    private var deferred = 0
    var retryDeferred = false
    func upgrades(_ catalog: Catalog) -> Bool { upgrade === catalog }

    init(task: BackgroundTask, provider: ThumbnailProvider, assets: [Asset],
         upgrade: Catalog? = nil, source: @escaping (Asset) -> URL?, finish: @escaping () -> Void) {
        self.task = task; self.provider = provider; self.entries = assets; self.finish = finish
        self.upgrade = upgrade
        self.source = source
        self.cacheGeneration = provider.cache.generation
    }

    func start() {
        task.state = .running
        guard let upgrade else { next(); return }
        task.fraction = nil
        Task {
            do {
                upgradeIDs = try await Task.detached(priority: .utility) { try upgrade.previewAssetIDs() }.value
                next()
            } catch {
                guard task.active else { return }
                task.state = .failed; task.message = error.localizedDescription; finish()
            }
        }
    }
    func cancel() {
        guard task.active else { return }
        ticket?.cancel(); ticket = nil
        task.state = .cancelled
        task.message = L10n.tr("a37778f17c5f")
        finish()
    }

    private func next() {
        guard task.active else { return }
        guard provider.cache.generation == cacheGeneration else { cancel(); return }
        if let upgrade {
            Task { await nextUpgrade(in: upgrade) }
            return
        }
        // A volume may have disappeared since the previous file. Do not reuse
        // a URL captured at import, or stop preparing unrelated volumes.
        var nextSource: URL?
        while processed < entries.count {
            if let url = source(entries[processed]) { nextSource = url; break }
            processed += 1
        }
        task.fraction = Double(processed) / Double(max(1, entries.count))
        task.message = L10n.tr("previews.progress", String(processed), String(entries.count))
        BackgroundTasks.shared.changed()
        guard let url = nextSource else {
            task.state = failures == 0 ? .finished : .failed
            if failures > 0 { task.message = L10n.tr("previews.failed", String(failures), String(entries.count)) }
            finish(); return
        }
        submit(entries[processed], url: url)
    }

    private enum Step {
        case ready(Asset, URL), unavailable, current
    }

    /// Resume after interruption by skipping the files already published for
    /// this build. Do not read the filtered browser rows or hold a database
    /// transaction, file grant or image buffer while waiting for the next photo.
    private func nextUpgrade(in catalog: Catalog) async {
        let cache = provider.cache
        do {
            while processed < upgradeIDs.count {
                let id = upgradeIDs[processed]
                let step = try await Task.detached(priority: .utility) { [source] () throws -> Step in
                    guard let asset = try catalog.asset(id: id), !asset.deleted else { return .current }
                    guard !cache.exists(ThumbnailProvider.browserKey(for: asset)) else { return .current }
                    guard !asset.isMissing, let url = source(asset) else { return .unavailable }
                    return .ready(asset, url)
                }.value
                guard task.active, cache.generation == cacheGeneration else { cancel(); return }
                switch step {
                case .current: break
                case .unavailable: deferred += 1
                case .ready(let asset, let url):
                    task.fraction = Double(processed) / Double(upgradeIDs.count)
                    task.message = L10n.tr("previews.progress", String(processed), String(upgradeIDs.count))
                    BackgroundTasks.shared.changed()
                    submit(asset, url: url)
                    return
                }
                processed += 1
            }
            guard task.active, cache.generation == cacheGeneration else { cancel(); return }
            if retryDeferred && (deferred > 0 || failures > 0) {
                retryDeferred = false; processed = 0; deferred = 0; failures = 0
                next()
                return
            }
            task.fraction = 1
            if failures > 0 {
                task.state = .failed
                task.message = L10n.tr("previews.failed", String(failures), String(upgradeIDs.count))
            } else if deferred > 0 {
                task.state = .finished
                task.message = L10n.tr("previews.deferred", String(deferred))
            } else {
                guard try cache.finishPreviewUpgrade(generation: cacheGeneration) else { cancel(); return }
                task.state = .finished
                task.message = L10n.tr("previews.progress", String(processed), String(processed))
            }
        } catch {
            guard task.active else { return }
            task.state = .failed; task.message = error.localizedDescription
        }
        finish()
    }

    private func submit(_ asset: Asset, url: URL) {
        task.message += " · " + asset.filename
        let key = ThumbnailProvider.browserKey(for: asset)
        provider.rememberDocument(ThumbnailProvider.document(from: asset), for: key.digest)
        provider.rememberSourceEdge(ThumbnailProvider.sourceLongEdge(of: asset), for: key.digest)
        let access = FileAccessStore.shared.access(to: url)
        ticket = provider.service.request(ThumbRequestSpec(key: key, source: access.url, asset: asset, isBackgroundWarm: true), priority: .background) {
            [weak self] result in
            withExtendedLifetime(access) {}
            DispatchQueue.main.async {
                guard let self, self.task.active else { return }
                if let data = result.data {
                    self.provider.histograms.ensurePreview(key: key, data: data, generation: self.cacheGeneration)
                }
                else { self.failures += 1 }
                self.processed += 1; self.ticket = nil
                // Yield to selection/scroll work between files.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.next() }
            }
        }
    }
}
