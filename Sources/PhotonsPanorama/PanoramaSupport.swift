import Foundation
import CoreGraphics
import CoreImage

/// A cooperative cancellation token shared by callers and long-running panorama work.
public final class PanoramaCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private let externalCancellation: () -> Bool

    public init(isCancelled: @escaping () -> Bool = { false }) {
        externalCancellation = isCancelled
    }

    public func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    public func check() throws {
        lock.lock()
        let flag = cancelled
        lock.unlock()
        if flag || externalCancellation() { throw CancellationError() }
    }
}

/// User-facing panorama failure with a plain message (no localization dependency here).
public struct PanoramaFailure: Error, LocalizedError, Sendable {
    public let message: String
    public var errorDescription: String? { message }

    public init(_ message: String) {
        self.message = message
    }
}

/// Minimal panorama engine surface needed by the linear DNG writer. P1 will expand this type;
/// the writer only needs the linear working space and the coverage-normalization kernel.
public final class PanoramaEngine {
    public static let linearSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    public typealias Progress = (String) -> Void

    public init() {}

    private static let normalizeKernel: CIColorKernel = {
        let source = """
        kernel vec4 photonsNormalizeCoverage(__sample s) {
            float a = s.a;
            if (a > 0.0) {
                return vec4(s.rgb / a, 1.0);
            }
            return vec4(0.0, 0.0, 0.0, 1.0);
        }
        """
        guard let kernel = CIColorKernel(source: source) else {
            fatalError("无法编译覆盖度归一化 Core Image kernel")
        }
        return kernel
    }()

    /// Undoes premultiplication by the accumulated alpha: covered pixels become opaque RGB / alpha,
    /// uncovered pixels become transparent black. Output alpha is 1 so downstream un-premultiplied
    /// rendering cannot scale the normalized RGB a second time.
    public static func normalizeCoverage(_ image: CIImage) -> CIImage {
        guard let output = normalizeKernel.apply(extent: image.extent, arguments: [image]) else {
            return image
        }
        return output
    }
}
