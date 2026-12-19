import CoreGraphics
import Foundation
import Observation
import PhotonsCatalog
import PhotonsLocalization
import PhotonsPanorama

/// 792 — the value snapshot the window's model consumes from a preview session.
public struct PanoramaPreviewRenderResult: Equatable {
    public let image: CGImage
    public let outputWidth: Int
    public let outputHeight: Int
    public let hfovDegrees: Double
    public let vfovDegrees: Double
    public let autoCropped: Bool

    public init(image: CGImage, outputWidth: Int, outputHeight: Int,
                hfovDegrees: Double, vfovDegrees: Double, autoCropped: Bool) {
        self.image = image
        self.outputWidth = outputWidth
        self.outputHeight = outputHeight
        self.hfovDegrees = hfovDegrees
        self.vfovDegrees = vfovDegrees
        self.autoCropped = autoCropped
    }

    public static func == (lhs: PanoramaPreviewRenderResult,
                           rhs: PanoramaPreviewRenderResult) -> Bool {
        lhs.image === rhs.image
            && lhs.outputWidth == rhs.outputWidth
            && lhs.outputHeight == rhs.outputHeight
            && lhs.hfovDegrees == rhs.hfovDegrees
            && lhs.vfovDegrees == rhs.vfovDegrees
            && lhs.autoCropped == rhs.autoCropped
    }
}

/// 791's `RotationPanoramaPreviewSession` is the production implementation; tests replace it with a
/// small fake through `PanoramaComposeDependencies.sessionFactory`.
public protocol PanoramaPreviewSessionProtocol: AnyObject {
    var defaultProjection: RotationPanoramaProjection { get }
    var residualPixels: Double { get }
    func render(projection: RotationPanoramaProjection, autoCrop: Bool,
                cancellation: PanoramaCancellation,
                progress: @escaping (String) -> Void) throws -> PanoramaPreviewRenderResult
    func compose(to url: URL, projection: RotationPanoramaProjection, autoCrop: Bool,
                 cancellation: PanoramaCancellation,
                 progress: @escaping (String) -> Void) throws -> RotationPanoramaComposeResult
}

extension RotationPanoramaPreviewSession: PanoramaPreviewSessionProtocol {
    public func render(projection: RotationPanoramaProjection, autoCrop: Bool,
                       cancellation: PanoramaCancellation,
                       progress: @escaping (String) -> Void) throws -> PanoramaPreviewRenderResult {
        let preview: RotationPanoramaPreviewSession.Preview = try self.render(
            projection: projection, autoCrop: autoCrop,
            cancellation: cancellation, progress: progress)
        return PanoramaPreviewRenderResult(image: preview.image,
                                           outputWidth: preview.outputWidth,
                                           outputHeight: preview.outputHeight,
                                           hfovDegrees: preview.hfovDegrees,
                                           vfovDegrees: preview.vfovDegrees,
                                           autoCropped: preview.autoCropped)
    }
}

public typealias PanoramaPreviewSessionFactory =
    ([URL], RotationPanoramaOptions, PanoramaCancellation,
     @escaping (String) -> Void) throws -> PanoramaPreviewSessionProtocol

/// Returns the newly imported asset id, or nil when the same content is already in the library.
public typealias PanoramaImportHandler = (URL, Asset) throws -> String?

public struct PanoramaComposeDependencies {
    public var queue: DispatchQueue
    public var sessionFactory: PanoramaPreviewSessionFactory
    private var customImporter: PanoramaImportHandler?
    public var importer: PanoramaImportHandler {
        get {
            customImporter ?? { _, _ in
                throw PanoramaFailure(Loc.t("合成失败：{0}", Loc.t("未打开库")))
            }
        }
        set { customImporter = newValue }
    }
    public var offscreenForTesting: Bool = false

    /// Non-nil only when the caller replaced `importer`; the model then uses the session's real
    /// `ImportService(.copy)` default instead.
    var explicitImporter: PanoramaImportHandler? { customImporter }

    public init() {
        queue = DispatchQueue(label: "photons.panorama.ui", qos: .userInitiated)
        sessionFactory = { urls, options, cancellation, progress in
            try RotationPanoramaPreviewSession(urls: urls, options: options,
                                               cancellation: cancellation, progress: progress)
        }
        customImporter = nil
        offscreenForTesting = false
    }
}

@MainActor
@Observable
public final class PanoramaComposeModel {
    public enum Phase: Equatable {
        case analyzing
        case ready
        case rendering
        case composing
        case failed(String)
    }

    public private(set) var phase: Phase = .analyzing
    public private(set) var previewImage: CGImage?
    public private(set) var projection: RotationPanoramaProjection = .perspective
    public private(set) var autoCrop: Bool = true
    public private(set) var statusText: String = ""
    public private(set) var progressText: String = ""
    public private(set) var errorBanner: String?
    public private(set) var composeProgress: String = ""
    public private(set) var renderCallCount = 0
    public private(set) var composeCallCount = 0
    public var onFinished: ((String) -> Void)?

    @ObservationIgnored private let session: CatalogSession
    @ObservationIgnored private let assets: [Asset]
    @ObservationIgnored private let dependencies: PanoramaComposeDependencies
    @ObservationIgnored private let importer: PanoramaImportHandler
    @ObservationIgnored private let urls: [URL]
    @ObservationIgnored private let token = PanoramaCancellation()
    @ObservationIgnored private var engineSession: PanoramaPreviewSessionProtocol?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var lastGood: (projection: RotationPanoramaProjection,
                                              autoCrop: Bool)?

    public init(session: CatalogSession, assets: [Asset],
                dependencies: PanoramaComposeDependencies = .init()) {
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

        if let custom = dependencies.explicitImporter {
            self.importer = custom
        } else if let service = session.makeImportService() {
            self.importer = { url, _ in
                let summary = try service.run(sources: [url], options: ImportOptions(mode: .copy))
                if summary.failed > 0 {
                    throw PanoramaFailure("导入失败")
                }
                return summary.addedAssetIDs.first
            }
        } else {
            self.importer = { _, _ in
                throw PanoramaFailure(Loc.t("未打开库"))
            }
        }

        if let missing {
            self.phase = .failed(missing)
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
            let result: Result<PanoramaPreviewSessionProtocol, Error>
            do {
                let created = try factory(inputURLs, RotationPanoramaOptions(),
                                          progressToken) { line in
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
        progressText = ""
        composeProgress = ""
    }

    public func windowDidClose() {
        cancel()
    }

    // MARK: - analysis

    private static func mappedAnalysisProgress(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("解码") {
            let numbers = trimmed.split(whereSeparator: { !$0.isNumber })
            if numbers.count >= 2 {
                return Loc.t("正在分析照片 {0}/{1}…",
                             String(numbers[0]), String(numbers[1]))
            }
        }
        if trimmed.contains("特征") || trimmed.contains("匹配") {
            return Loc.t("正在对齐照片…")
        }
        if trimmed.contains("拟合画布") || trimmed.contains("构建接缝")
            || trimmed.contains("估计曝光") {
            return Loc.t("正在生成预览…")
        }
        return trimmed
    }

    private func handleAnalysisProgress(_ line: String) {
        guard !closed, phase == .analyzing else { return }
        if let mapped = Self.mappedAnalysisProgress(line) {
            progressText = mapped
        }
    }

    private func finishAnalysis(_ result: Result<PanoramaPreviewSessionProtocol, Error>,
                                generation startGeneration: Int) {
        guard !closed, startGeneration == generation else { return }
        switch result {
        case .success(let session):
            engineSession = session
            projection = session.defaultProjection
            autoCrop = true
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
        let requestedProjection = projection
        let requestedAutoCrop = autoCrop
        let cancellation = token
        let queue = dependencies.queue

        renderCallCount += 1
        if previewImage != nil {
            phase = .rendering
            progressText = Loc.t("更新预览…")
        }

        queue.async { [weak self] in
            let result: Result<PanoramaPreviewRenderResult, Error>
            do {
                result = .success(try session.render(projection: requestedProjection,
                                                     autoCrop: requestedAutoCrop,
                                                     cancellation: cancellation,
                                                     progress: { _ in }))
            } catch {
                result = .failure(error)
            }
            Task { @MainActor [weak self] in
                self?.finishRender(result, generation: requestGeneration,
                                   projection: requestedProjection,
                                   autoCrop: requestedAutoCrop,
                                   residual: session.residualPixels)
            }
        }
    }

    private func finishRender(_ result: Result<PanoramaPreviewRenderResult, Error>,
                              generation requestGeneration: Int,
                              projection requestedProjection: RotationPanoramaProjection,
                              autoCrop requestedAutoCrop: Bool,
                              residual: Double) {
        guard !closed, requestGeneration == generation else { return }
        switch result {
        case .success(let rendered):
            previewImage = rendered.image
            statusText = Loc.t("{0} 张照片 · 输出 {1} × {2} · 视角 {3}° × {4}° · 对齐 {5} px",
                               String(describing: assets.count),
                               String(describing: rendered.outputWidth),
                               String(describing: rendered.outputHeight),
                               String(format: "%.1f", rendered.hfovDegrees),
                               String(format: "%.1f", rendered.vfovDegrees),
                               String(format: "%.2f", residual))
            phase = .ready
            progressText = ""
            errorBanner = nil
            lastGood = (requestedProjection, requestedAutoCrop)
        case .failure(let error):
            if error is CancellationError { return }
            if previewImage != nil {
                if let lastGood {
                    projection = lastGood.projection
                    autoCrop = lastGood.autoCrop
                }
                errorBanner = Loc.t("预览失败：{0}", Self.message(for: error))
                phase = .ready
                progressText = ""
            } else {
                phase = .failed(Self.message(for: error))
                progressText = ""
            }
        }
    }

    public func selectProjection(_ p: RotationPanoramaProjection) {
        guard p != projection, !closed, previewImage != nil else { return }
        switch phase {
        case .composing, .failed:
            return
        default:
            break
        }
        projection = p
        requestRender()
    }

    public func setAutoCrop(_ on: Bool) {
        guard on != autoCrop, !closed, previewImage != nil else { return }
        switch phase {
        case .composing, .failed:
            return
        default:
            break
        }
        autoCrop = on
        requestRender()
    }

    // MARK: - compose

    public func compose() {
        guard phase == .ready, !closed else { return }
        guard let session = engineSession else { return }
        guard let firstAsset = assets.first else {
            errorBanner = Loc.t("合成失败：{0}", Loc.t("至少需要选中两张照片"))
            return
        }

        composeCallCount += 1
        let requestedProjection = projection
        let requestedAutoCrop = autoCrop
        let cancellation = token
        let queue = dependencies.queue
        let importer = self.importer
        let composeGeneration = generation
        let rawStem = (firstAsset.filename as NSString).deletingPathExtension
        let stem = rawStem.isEmpty ? "panorama" : rawStem
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photons-panorama-\(UUID().uuidString)", isDirectory: true)
        let tempURL = tempDir.appendingPathComponent("\(stem)-panorama.dng")

        phase = .composing
        composeProgress = Loc.t("正在合成全景…")

        queue.async { [weak self] in
            let result: Result<(String?, RotationPanoramaComposeResult), Error>
            do {
                try FileManager.default.createDirectory(at: tempDir,
                                                        withIntermediateDirectories: true)
                let composed = try session.compose(
                    to: tempURL, projection: requestedProjection,
                    autoCrop: requestedAutoCrop, cancellation: cancellation) { line in
                        Task { @MainActor [weak self] in
                            guard let self, !self.closed, self.phase == .composing else { return }
                            self.composeProgress = Loc.t("正在合成全景…")
                                + (line.isEmpty ? "" : " " + line)
                        }
                    }
                let id = try importer(tempURL, firstAsset)
                result = .success((id, composed))
            } catch {
                result = .failure(error)
            }
            Task { @MainActor [weak self] in
                self?.finishCompose(result, tempDirectory: tempDir,
                                    generation: composeGeneration)
            }
        }
    }

    private func finishCompose(_ result: Result<(String?, RotationPanoramaComposeResult), Error>,
                               tempDirectory: URL,
                               generation composeGeneration: Int) {
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        guard !closed, composeGeneration == generation else { return }
        switch result {
        case .failure(let error):
            if error is CancellationError { return }
            errorBanner = Loc.t("合成失败：{0}", Self.message(for: error))
            phase = .ready
            composeProgress = ""
        case .success(let (assetID, _)):
            guard let assetID else {
                errorBanner = Loc.t("合成结果已经在库里（内容相同）")
                phase = .ready
                composeProgress = ""
                return
            }
            session.panoramaDidImport(assetID: assetID)
            errorBanner = nil
            composeProgress = ""
            phase = .ready
            onFinished?(assetID)
        }
    }

    private static func message(for error: Error) -> String {
        if let failure = error as? PanoramaFailure { return failure.message }
        return error.localizedDescription
    }
}
