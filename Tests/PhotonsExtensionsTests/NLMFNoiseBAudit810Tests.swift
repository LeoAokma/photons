import XCTest
import NonlocalMatchFilter
@testable import PhotonsExtensions

/// §810 F156: when `measureNoise == false`, both `noiseA` and `noiseB` must be
/// validated as four finite non-negative values before any pipeline/core index access.
final class NLMFNoiseBAudit810Tests: XCTestCase {

    private func makeTmpDir() throws -> URL {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("nlmf810-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        return tmp
    }

    private func dummyModel(in dir: URL) -> URL {
        let model = dir.appendingPathComponent("dummy.mlpackage")
        FileManager.default.createFile(atPath: model.path, contents: Data())
        return model
    }

    private func options(model: URL, a: [Double], b: [Double],
                         measureNoise: Bool = false) -> NLMFDenoiseOptions {
        var o = NLMFDenoiseOptions(modelURL: model)
        o.measureNoise = measureNoise
        o.noiseA = a
        o.noiseB = b
        return o
    }

    private func assertBadNoise(a: [Double], b: [Double],
                                file: StaticString = #filePath, line: UInt = #line) throws {
        let tmp = try makeTmpDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let model = dummyModel(in: tmp)
        let input = tmp.appendingPathComponent("in.dng")
        let output = tmp.appendingPathComponent("out.dng")
        let opts = options(model: model, a: a, b: b)
        XCTAssertThrowsError(
            try NLMFDenoiseService().denoise(input: input, output: output, options: opts),
            "noiseA=\(a) noiseB=\(b) must be rejected before pipeline IO",
            file: file, line: line
        ) { error in
            guard let failure = error as? NLMFDenoiseFailure else {
                XCTFail("expected NLMFDenoiseFailure, got \(error)", file: file, line: line)
                return
            }
            XCTAssertEqual(failure.code, "bad_noise", file: file, line: line)
        }
    }

    func testEmptyNoiseBThrowsBadNoise() throws {
        try assertBadNoise(a: [0.0004, 0.0003, 0.0004, 0.0003], b: [])
    }

    func testTwoValueNoiseBThrowsBadNoise() throws {
        try assertBadNoise(a: [0.0004, 0.0003, 0.0004, 0.0003], b: [3e-6, 1e-6])
    }

    func testNoiseAAndNoiseBMustBeFourFiniteNonNegativeValues() throws {
        let goodA = [0.0004, 0.0003, 0.0004, 0.0003]
        let goodB = [3e-6, 1e-6, 1e-6, 1e-6]
        try assertBadNoise(a: [0.0004, 0.0003, 0.0004], b: goodB)
        try assertBadNoise(a: goodA, b: [3e-6, 1e-6, 1e-6, 1e-6, 1e-6])
        try assertBadNoise(a: goodA, b: [-1e-6, 1e-6, 1e-6, 1e-6])
        try assertBadNoise(a: goodA, b: [.nan, 1e-6, 1e-6, 1e-6])
        try assertBadNoise(a: goodA, b: [.infinity, 1e-6, 1e-6, 1e-6])
        try assertBadNoise(a: [-0.0004, 0.0003, 0.0004, 0.0003], b: goodB)
        try assertBadNoise(a: [.nan, 0.0003, 0.0004, 0.0003], b: goodB)
        try assertBadNoise(a: goodA, b: [2.0, 1e-6, 1e-6, 1e-6])
    }

    func testValidNoisePairsPassValidationAndReachPipeline() throws {
        let tmp = try makeTmpDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let model = dummyModel(in: tmp)
        let input = tmp.appendingPathComponent("missing.dng")
        let output = tmp.appendingPathComponent("out.dng")
        let opts = options(model: model,
                           a: [0.0004, 0.0003, 0.0004, 0.0003],
                           b: [3e-6, 1e-6, 1e-6, 1e-6])
        XCTAssertThrowsError(
            try NLMFDenoiseService().denoise(input: input, output: output, options: opts)
        ) { error in
            let failure = error as? NLMFDenoiseFailure
            XCTAssertEqual(failure?.code, "pipeline",
                           "valid noise pairs should pass validation and fail on missing input")
        }
    }

    func testPipelineDirectCallWithBadNoiseThrowsInsteadOfTrapping() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let fixture = root.appendingPathComponent("Tests/Fixtures/small-rggb.dng")
        let tmp = try makeTmpDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let request = DenoiseRequest(
            input: fixture,
            output: tmp.appendingPathComponent("out.dng"),
            mlpackage: tmp.appendingPathComponent("missing.mlpackage").path,
            a: [0.0004, 0.0003, 0.0004, 0.0003],
            b: [])
        XCTAssertThrowsError(try DenoisePipeline.run(request)) { error in
            XCTAssertTrue(error is PipelineError, "expected PipelineError, got \(error)")
        }
    }

    func testCoreMLDenoiserRejectsBadNoiseByThrowing() throws {
        let job = NLMFDenoiseJob()
        let url = try XCTUnwrap(job.resolvedModel(environment: [:]))
        let denoiser = try CoreMLDenoiser(mlpackage: url.path,
                                         layout: PackedLayout(cfa: "rggb"))
        let W = denoiser.mosaicWindow
        let mosaic = [Float](repeating: 0, count: W * W)
        let good = [0.0004, 0.0003, 0.0004, 0.0003]
        XCTAssertThrowsError(
            try denoiser.denoiseWindow(mosaic, window: W, shot: good, read: [1e-6, 1e-6])
        ) { error in
            XCTAssertTrue(error is CoreMLError, "expected CoreMLError, got \(error)")
        }
        XCTAssertThrowsError(
            try denoiser.denoiseWindow(mosaic, window: W, shot: good, read: [])
        ) { error in
            XCTAssertTrue(error is CoreMLError, "expected CoreMLError, got \(error)")
        }
    }
}
