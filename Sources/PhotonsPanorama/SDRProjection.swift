import Foundation
import CoreImage
import simd

/// Hue-preserving SDR shoulder used for the IFD0 preview. It depends only on the pixel, so zoom,
/// crop, tile boundaries and output size cannot change the exposure. Values below 0.8 remain
/// unchanged; non-finite and negative components are treated as zero.
public enum SDRProjection {
    public static func map(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        func clean(_ x: Float) -> Float {
            (x > 0 && x <= Float.greatestFiniteMagnitude) ? x : 0
        }
        let v = SIMD3<Float>(clean(rgb.x), clean(rgb.y), clean(rgb.z))
        let peak = max(v.x, max(v.y, v.z))
        guard peak > 0.8 else { return v }
        let mapped: Float = 0.8 + 0.2 * (peak - 0.8) / (peak - 0.6)
        return v * (mapped / peak)
    }

    private static let kernel: CIColorKernel = {
        let source = """
        kernel vec4 photonsSDRProjection(__sample s) {
            vec3 v = vec3(
                (s.r > 0.0 && s.r <= 3.4028234e38) ? s.r : 0.0,
                (s.g > 0.0 && s.g <= 3.4028234e38) ? s.g : 0.0,
                (s.b > 0.0 && s.b <= 3.4028234e38) ? s.b : 0.0);
            float p = max(v.r, max(v.g, v.b));
            if (p > 0.8) {
                float mapped = 0.8 + 0.2 * (p - 0.8) / (p - 0.6);
                v = v * (mapped / p);
            }
            return vec4(v, s.a);
        }
        """
        guard let kernel = CIColorKernel(source: source) else {
            fatalError("无法编译 SDR 投影 Core Image kernel")
        }
        return kernel
    }()

    public static func image(_ image: CIImage) -> CIImage {
        guard let output = kernel.apply(extent: image.extent, arguments: [image]) else {
            return image
        }
        return output
    }
}
