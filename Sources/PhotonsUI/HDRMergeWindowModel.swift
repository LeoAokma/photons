import CoreGraphics
import Foundation
import Observation
import PhotonsCatalog
import PhotonsHDRMerge
import PhotonsLocalization
import PhotonsPanorama

/// 798 — the value snapshot the window's model consumes from a preview session. The production
/// implementation is `HDRMergePreviewSession`; tests replace it through
/// `HDRMergeWindowDependencies.sessionFactory`.
public protocol HDRMergePreviewSessionProtocol: AnyObject {
    func render(deghost: HDRMergeDeghost, cancellation: PanoramaCancellation,
                progress: @escaping (String) -> Void) throws -> HDRMergePreviewResult
}

extension HDRMergePreviewSession: HDRMergePreviewSessionProtocol {
    public func render(deghost: HDRMergeDeghost, cancellation: PanoramaCancellation,
                       progress: @escaping (String) -> Void) throws -> HDRMergePreviewResult {
        try render(deghost: deghost, cancellation: cancellation)
    }
}

public typealias HDRMergePreviewSessionFactory =
    ([URL], Int, PanoramaCancellation, @escaping (String) -> Void) throws -> HDRMergePreviewSessionProtocol

public struct HDRMergeWindowDependencies {
    public var queue: DispatchQueue
    public var sessionFactory: HDRMergePreviewSessionFactory
    public var offscreenForTesting: Bool

    public init() {
        queue = DispatchQueue(label: "photons.hdrmerge.ui", qos: .userInitiated)
        sessionFactory = { urls, edge, token, progress in
            try HDRMergePreviewSession(urls: urls, previewLongEdge: edge,
                                       cancellation: token, progress: progress)
        }
        offscreenForTesting = false
    }
}

/// 798 — the HDR merge window model: analyze the captured selection once, render per deghost level,
/// and start the existing session merge path on compose.
@MainActor
@Observable
public final class HDRMergeWindowModel {
    public enum Phase: Equatable {
        case analyzing
        case ready
        case rendering
        case composing
        case failed(String)
    }

    public private(set) var phase: Phase = .analyzing
    public private(set) var previewImage: CGImage?
    public private(set) var deghost: HDRMergeDeghost = .medium
    public private(set) var statusText: String = ""
    public private(set) var progressText: String = ""
    public private(set) var errorBanner: String?
    public private(set) var composeProgress: String = ""
    public private(set) var ghostFraction: Double = 0
    public private(set) var previewWidth: Int = 0
    public private(set) var previewHeight: Int = 0
    public private(set) var renderCallCount = 0
    public private(set) var composeCallCount = 0
    public var onFinished: ((String) -> Void)?

    @ObservationIgnored private let session: CatalogSession
    @ObservationIgnored private let assets: [Asset]
    @ObservationIgnored private let dependencies: HDRMergeWindowDependencies
    @ObservationIgnored private let urls: [URL]
    @ObservationIgnored private let token = PanoramaCancellation()
    @ObservationIgnored private var engineSession: HDRMergePreviewSessionProtocol?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var lastGood: HDRMergeDeghost?
    @ObservationIgnored private var pollTimer: Timer?

    public init(session: CatalogSession, assets: [Asset],
                dependencies: HDRMergeWindowDependencies = .init()) {
        self.session = session
        self.assets = assets
        self.dependencies = dependencies

        var resolvedURLs: [URL] = []
        var missing: String?
        for asset in assets {
            if let url = session.fileURL(for: asset) {
                resolvedURLs.append(url)
            } else if missing == nil {
                missing = Loc.t("选中的照片有缺失文件：{0}", asset.filename)
            }
        }
        self.urls = resolvedURLs

        if let missing {
            self.phase = .failed(missing)
            self.progressText = ""
        } else if resolvedURLs.count < 2 {
            self.phase = .failed(Loc.t("至少需要选中两张 DNG"))
            self.progressText = ""
        }
    }

    // MARK: - lifecycle

    /// Called once after the window is on screen.
    public func start() {
        guard !started, !closed else { return }
        started = true
        if case .failed = phase { return }
        phase = .analyzing
        progressText = Loc.t("正在分析照片…")

        let factory = dependencies.sessionFactory
        let queue = dependencies.queue
        let inputURLs = urls
        let progressToken = token
        let startGeneration = generation

        queue.async { [weak self] in
            let result: Result<HDRMergePreviewSessionProtocol, Error>
            do {
                let created = try factory(inputURLs, 1024, progressToken) { line in
                    Task { @MainActor [weak self] in
                        self?.handleAnalysisProgress(line)
                    }
                }
                result = .success(created)
            } catch {
                result = .failure(error)
            }
            Task { @MainActor [weak self] in
                self?.finishAnalysis(result, generation: startGeneration)
            }
        }
    }

    public func cancel() {
        closed = true
        generation &+= 1
        token.cancel()
        stopPollTimer()
        progressText = ""
        composeProgress = ""
    }

    public func windowDidClose() {
        cancel()
    }

    // MARK: - analysis

    private func handleAnalysisProgress(_ line: String) {
        guard !closed, phase == .analyzing else { return }
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if trimmed.hasPrefix("解码") {
            let numbers = trimmed.split(whereSeparator: { !$0.isNumber })
            if numbers.count >= 2 {
                progressText = Loc.t("正在分析照片 {0}/{1}…",
                                     String(numbers[0]), String(numbers[1]))
                return
            }
        }
        progressText = trimmed
    }

    private func finishAnalysis(_ result: Result<HDRMergePreviewSessionProtocol, Error>,
                                generation startGeneration: Int) {
        guard !closed, startGeneration == generation else { return }
        switch result {
        case .success(let session):
            engineSession = session
            requestRender()
        case .failure(let error):
            if error is CancellationError { return }
            phase = .failed(Self.message(for: error))
            progressText = ""
        }
    }

    // MARK: - preview rendering

    private func requestRender() {
        guard !closed, let session = engineSession else { return }
        generation &+= 1
        let requestGeneration = generation
        let requestedDeghost = deghost
        let cancellation = token
        let queue = dependencies.queue

        renderCallCount += 1
        if previewImage != nil {
            phase = .rendering
            progressText = Loc.t("更新预览…")
        }

        queue.async { [weak self] in
            let result: Result<HDRMergePreviewResult, Error>
            do {
                result = .success(try session.render(deghost: requestedDeghost,
                                                     cancellation: cancellation,
                                                     progress: { _ in }))
            } catch {
                result = .failure(error)
            }
            Task { @MainActor [weak self] in
                self?.finishRender(result, generation: requestGeneration,
                                   requestedDeghost: requestedDeghost)
            }
        }
    }

    private func finishRender(_ result: Result<HDRMergePreviewResult, Error>,
                              generation requestGeneration: Int,
                              requestedDeghost: HDRMergeDeghost) {
        guard !closed, requestGeneration == generation else { return }
        switch result {
        case .success(let rendered):
            previewImage = rendered.image
            previewWidth = rendered.width
            previewHeight = rendered.height
            ghostFraction = rendered.ghostFraction
            if requestedDeghost == .none {
                statusText = Loc.t("预览 {0} × {1}，未去鬼影",
                                   String(rendered.width), String(rendered.height))
            } else {
                statusText = Loc.t("预览 {0} × {1}，鬼影占 {2}%",
                                   String(rendered.width), String(rendered.height),
                                   String(format: "%.1f", rendered.ghostFraction * 100))
            }
            phase = .ready
            progressText = ""
            errorBanner = nil
            lastGood = requestedDeghost
        case .failure(let error):
            if error is CancellationError { return }
            if previewImage != nil {
                if let lastGood { deghost = lastGood }
                errorBanner = Loc.t("预览失败：{0}", Self.message(for: error))
                phase = .ready
                progressText = ""
            } else {
                phase = .failed(Self.message(for: error))
                progressText = ""
            }
        }
    }

    public func selectDeghost(_ p: HDRMergeDeghost) {
        guard p != deghost, !closed, previewImage != nil else { return }
        switch phase {
        case .composing, .failed:
            return
        default:
            break
        }
        deghost = p
        requestRender()
    }

    // MARK: - compose

    public func compose() {
        guard phase == .ready, !closed else { return }
        composeCallCount += 1
        let baseline = session.hdrMergeCompletionCount
        let ids = session.hdrMergeSelection(deghost: deghost, assets: assets)
        if ids.isEmpty {
            errorBanner = session.lastHDRMergeError
            return
        }

        phase = .composing
        composeProgress = Loc.t("准备合成…")
        stopPollTimer()
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollCompose(baseline: baseline)
            }
        }
        pollTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func pollCompose(baseline: Int) {
        guard !closed, phase == .composing else {
            stopPollTimer()
            return
        }
        if session.hdrMergeCompletionCount > baseline {
            stopPollTimer()
            if let error = session.lastHDRMergeError {
                phase = .ready
                composeProgress = ""
                errorBanner = error
            } else if let report = session.lastHDRMergeReport {
                phase = .ready
                composeProgress = ""
                errorBanner = nil
                onFinished?(report.assetID)
            } else {
                errorBanner = Loc.t("合成失败：{0}", Loc.t("合成结果未能加入照片库"))
                phase = .ready
                composeProgress = ""
            }
        } else {
            composeProgress = session.lastHDRMergeProgress ?? Loc.t("合成中…")
        }
    }

    private func stopPollTimer() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private static func message(for error: Error) -> String {
        if let failure = error as? HDRMergeService.Failure { return failure.description }
        if let pipeline = error as? HDRMergePipelineError { return pipeline.description }
        return error.localizedDescription
    }
}
