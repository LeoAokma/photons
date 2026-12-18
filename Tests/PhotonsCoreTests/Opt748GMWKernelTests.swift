import XCTest
import Metal
import CryptoKit
@testable import PhotonsCore

/// 748 — bit-equivalence evidence for the two GMW kernel changes:
///   1. full S1.5 `encodeBase` output on a deterministic colour + edge fixture must match the
///      pre-opt748 SHA-256 byte for byte (covers both the chroma centre-texel reuse and the
///      luma bilateral spatial-weight table);
///   2. the threadgroup `wsTab` entries must have the same `UInt32` bit pattern as the per-tap
///      `exp(-float(dx*dx + dy*dy) * invSpatial)` expression it replaces.
final class Opt748GMWKernelTests: XCTestCase {

    private func makeTexture(_ device: MTLDevice, w: Int, h: Int) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w,
                                                         height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .shared
        return try XCTUnwrap(device.makeTexture(descriptor: d), "rgba16Float texture")
    }

    private func fixture(w: Int, h: Int) -> [Float16] {
        var seed: UInt32 = 0x748
        func rnd() -> Double {
            seed = seed &* 1664525 &+ 1013904223
            return Double(seed >> 8) / Double(1 << 24)
        }
        var rgba = [Float16](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let base: (Double, Double, Double)
                if x < w / 2 {
                    base = y < h / 2 ? (0.18, 0.11, 0.07) : (0.42, 0.30, 0.16)
                } else {
                    base = y < h / 2 ? (0.08, 0.14, 0.05) : (0.55, 0.40, 0.28)
                }
                let line = (y % 17 == 0) && (x % 29 != 0)
                let amp = line ? 0.0 : 0.02
                let r = line ? base.0 * 0.25 : base.0 + (rnd() - 0.5) * 2 * amp
                let g = line ? base.1 * 0.25 : base.1 + (rnd() - 0.5) * 2 * amp
                let b = line ? base.2 * 0.25 : base.2 + (rnd() - 0.5) * 2 * amp
                let i = (y * w + x) * 4
                rgba[i] = Float16(r)
                rgba[i + 1] = Float16(g)
                rgba[i + 2] = Float16(b)
                rgba[i + 3] = 1
            }
        }
        return rgba
    }

    private func sha256(_ bytes: [UInt8]) -> String {
        SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined()
    }

    func testGmwBaseMatchesOpt748ReferenceHash() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let w = 192, h = 128
        let rgba = fixture(w: w, h: h)
        let src = try makeTexture(device, w: w, h: h)
        rgba.withUnsafeBytes { raw in
            src.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0,
                        withBytes: raw.baseAddress!, bytesPerRow: w * 8)
        }
        let base = try makeTexture(device, w: w, h: h)
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let cb = try XCTUnwrap(queue.makeCommandBuffer())
        try PostDenoise.encodeBase(cb: cb, source: src, destination: base,
                                   scratch: { _, ww, hh, fmt in
                                       let d = MTLTextureDescriptor.texture2DDescriptor(
                                           pixelFormat: fmt, width: ww, height: hh, mipmapped: false)
                                       d.usage = [.shaderRead, .shaderWrite]
                                       d.storageMode = .shared
                                       return try XCTUnwrap(device.makeTexture(descriptor: d))
                                   })
        cb.commit()
        cb.waitUntilCompleted()
        if let error = cb.error { XCTFail("S1.5 command buffer: \(error)") }

        var raw = [Float16](repeating: 0, count: w * h * 4)
        raw.withUnsafeMutableBytes { buf in
            base.getBytes(buf.baseAddress!, bytesPerRow: w * 8,
                          from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        }
        let bytes = raw.withUnsafeBytes { Array($0) }
        let digest = sha256(bytes)
        print("OPT748 · gmw base sha256 = \(digest)")
        XCTAssertEqual(digest, "d94f07a9fdaff774dcafe0c5ea98b86d6293bed2deed448837f6f494989c3ab6",
                       "748 kernels must be bit-identical to the pre-change GMW output")
    }

    /// `PHOTONS_BENCH=1 swift test --filter testGmwBaseBench` prints the end-to-end S1.5 time at a
    /// medium synthetic frame; it is opt-in for the same reason every other wall-clock probe is.
    func testGmwBaseBench() throws {
        guard ProcessInfo.processInfo.environment["PHOTONS_BENCH"] == "1" else {
            throw XCTSkip("set PHOTONS_BENCH=1 to time encodeBase")
        }
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let w = 2048, h = 1536
        let rgba = fixture(w: w, h: h)
        let src = try makeTexture(device, w: w, h: h)
        rgba.withUnsafeBytes { raw in
            src.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0,
                        withBytes: raw.baseAddress!, bytesPerRow: w * 8)
        }
        let base = try makeTexture(device, w: w, h: h)
        let queue = try XCTUnwrap(device.makeCommandQueue())
        var cache: [String: MTLTexture] = [:]
        func scratch(_ label: String, ww: Int, hh: Int, fmt: MTLPixelFormat) throws -> MTLTexture {
            let key = "\(label)|\(ww)x\(hh)|\(fmt.rawValue)"
            if let t = cache[key] { return t }
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: fmt, width: ww,
                                                             height: hh, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .shared
            let t = try XCTUnwrap(device.makeTexture(descriptor: d))
            cache[key] = t
            return t
        }
        func once() throws -> Double {
            let cb = try XCTUnwrap(queue.makeCommandBuffer())
            let t0 = CFAbsoluteTimeGetCurrent()
            try PostDenoise.encodeBase(cb: cb, source: src, destination: base,
                                       scratch: scratch)
            cb.commit()
            cb.waitUntilCompleted()
            if let error = cb.error { XCTFail("bench: \(error)") }
            return (CFAbsoluteTimeGetCurrent() - t0) * 1000
        }
        _ = try once()
        _ = try once()
        var samples: [Double] = []
        for _ in 0..<7 { samples.append(try once()) }
        samples.sort()
        let median = samples[samples.count / 2]
        print(String(format: "OPT748 · bench %dx%d encodeBase median %.2f ms min %.2f ms",
                     w, h, median, samples[0]))
    }

    func testSpatialWeightTableMatchesPerTapExpBitwise() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        kernel void ws_probe(device uint *out [[buffer(0)]],
                             uint tid [[thread_position_in_threadgroup]],
                             uint gid [[thread_position_in_grid]]) {
            threadgroup float wsTab[81];
            int r = 4, side = 9;
            float invSpatial = 1.0f / 32.0f;
            int lane = int(tid);
            for (int idx = lane; idx < 81; idx += 256) {
                int ty = idx / side, tx = idx - ty * side;
                int dx = tx - r, dy = ty - r;
                wsTab[idx] = exp(-float(dx * dx + dy * dy) * invSpatial);
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
            if (int(gid) < 81) {
                int idx = int(gid);
                int ty = idx / side, tx = idx - ty * side;
                int dx = tx - r, dy = ty - r;
                float old = exp(-float(dx * dx + dy * dy) * invSpatial);
                out[idx * 2] = as_type<uint>(old);
                out[idx * 2 + 1] = as_type<uint>(wsTab[idx]);
            }
        }
        """
        let library = try device.makeLibrary(source: source, options: nil)
        let fn = try XCTUnwrap(library.makeFunction(name: "ws_probe"))
        let pso = try device.makeComputePipelineState(function: fn)
        let buffer = try XCTUnwrap(device.makeBuffer(length: 81 * 2 * MemoryLayout<UInt32>.stride,
                                                     options: .storageModeShared))
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let cb = try XCTUnwrap(queue.makeCommandBuffer())
        let enc = try XCTUnwrap(cb.makeComputeCommandEncoder())
        enc.setComputePipelineState(pso)
        enc.setBuffer(buffer, offset: 0, index: 0)
        enc.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1),
                                 threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        if let error = cb.error { XCTFail("ws probe: \(error)") }

        let ptr = buffer.contents().bindMemory(to: UInt32.self, capacity: 162)
        for idx in 0..<81 {
            XCTAssertEqual(ptr[idx * 2], ptr[idx * 2 + 1],
                           "tap \(idx): table bitPattern must equal per-tap exp bitPattern")
        }
        XCTAssertEqual(ptr[0], ptr[8 * 2], "corner values symmetric")
        XCTAssertNotEqual(ptr[40 * 2], ptr[0], "centre differs from corner")
    }
}
