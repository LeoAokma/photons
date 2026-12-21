import XCTest
import Metal
@testable import PhotonsCore

/// 802 — S3.10 的 q/p 限制块几何必须三处一致：pack 读的 `b × b` 平面块（`b = max(1, q/p)`）、
/// bounds 的 `ceil(w/q) × ceil(h/q)` 尺寸、apply 的 `q` uniform。旧实现里 `q = round(4·S)` 不一定是
/// 基面 stride `p = round(2·S)` 的整数倍（S=0.75/1.2/1.3/1.7），pack 按 `b·p` canvas px 覆盖，
/// apply 却按 `q` canvas px 映射，右侧/底部读到更早位置的块。
///
/// 这个审计用**真实 kernel**（luma + pack + apply）和逐像素暴力参考对比：
///   · 非整数档块窗必须是 p 的整数倍、覆盖整个画布；
///   · pack 的每个 bounds texel 等于其 q×q canvas 块内 luma 的 min/max；
///   · apply 的正向 allowance / 负向 `lo − I` 钳位与暴力参考一致，包括右/下边缘。
final class SharpenGridAudit802Tests: XCTestCase {

    private struct ProbeSharpenParams {
        var a: SIMD4<Float>
        var b: SIMD4<Int32>
        var c: SIMD4<Int32>
        var d: SIMD4<Int32>
        var e: SIMD4<Float>
        var f: SIMD4<Float>
    }

    private let auditScales: [Double] = [0.75, 1.2, 1.3, 1.7]
    private let canvasWidth = 6000
    private let canvasHeight = 37
    private let lumaWeights: (Double, Double, Double) = (0.2126, 0.7152, 0.0722)

    // MARK: - fixtures

    /// A synthetic canvas whose local min/max changes across x and y, so a block read from the wrong
    /// canvas position produces a visibly different `(lo, hi)`.
    private func makeSource(width: Int, height: Int) -> [Float16] {
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let cx = x / 11, cy = y / 7
                let lo = 0.04 + 0.018 * Double((cx * 3 + cy * 5) % 8)
                let hi = 0.34 + 0.065 * Double((cx * 5 + cy * 3) % 9)
                let v = Float16(((x + 2 * y) & 1) == 0 ? lo : hi)
                let i = (y * width + x) * 4
                rgba[i] = v
                rgba[i + 1] = v
                rgba[i + 2] = v
                rgba[i + 3] = 1
            }
        }
        return rgba
    }

    private func makeTexture(_ device: MTLDevice, width: Int, height: Int,
                             fill: Float16? = nil) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                                                            width: width, height: height,
                                                            mipmapped: false)
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        if let fill {
            var raw = [Float16](repeating: 0, count: width * height * 4)
            for i in 0..<(width * height) {
                raw[i * 4] = fill
                raw[i * 4 + 1] = fill
                raw[i * 4 + 2] = fill
                raw[i * 4 + 3] = 1
            }
            raw.withUnsafeBytes { buf in
                tex.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: buf.baseAddress!, bytesPerRow: width * 8)
            }
        }
        return tex
    }

    private func upload(_ rgba: [Float16], to texture: MTLTexture, width: Int, height: Int) {
        rgba.withUnsafeBytes { buf in
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: buf.baseAddress!, bytesPerRow: width * 8)
        }
    }

    private func readback(_ texture: MTLTexture, width: Int, height: Int) -> [Float16] {
        var raw = [Float16](repeating: 0, count: width * height * 4)
        raw.withUnsafeMutableBytes { buf in
            texture.getBytes(buf.baseAddress!, bytesPerRow: width * 8,
                             from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        return raw
    }

    private func dispatch(_ enc: MTLComputeCommandEncoder, _ pipeline: MTLComputePipelineState,
                          width: Int, height: Int) {
        let tw = max(1, min(pipeline.threadExecutionWidth, width))
        let th = max(1, pipeline.maxTotalThreadsPerThreadgroup / tw)
        enc.dispatchThreadgroups(
            MTLSize(width: (width + tw - 1) / tw, height: (height + th - 1) / th, depth: 1),
            threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
    }

    private func params(width w: Int, height h: Int, conv: RenderGraph.SharpenScale,
                        amount: Float, detail: Float, masking: Float) -> ProbeSharpenParams {
        let p = conv.planeStride
        let q = conv.block
        let qW = max(1, (w + q - 1) / q)
        let qH = max(1, (h + q - 1) / q)
        return ProbeSharpenParams(
            a: SIMD4(amount, Float(conv.radius), detail, masking),
            b: SIMD4(Int32(w), Int32(h), Int32(q), 1),
            c: SIMD4(Int32(qW), Int32(qH), 0, 0),
            d: SIMD4(Int32(w), Int32(h), Int32(p), 0),
            e: SIMD4(0.2126, 0.7152, 0.0722, Float(conv.kneeLow)),
            f: SIMD4(Float(conv.kneeHigh), 8, 4.0, 0))
    }

    // MARK: - brute-force reference

    private func luma(_ rgba: [Float16], width: Int, x: Int, y: Int) -> Float {
        let i = (y * width + x) * 4
        let r = max(Float(rgba[i]), 0), g = max(Float(rgba[i + 1]), 0)
        let b = max(Float(rgba[i + 2]), 0)
        return r * 0.2126 + g * 0.7152 + b * 0.0722
    }

    /// 逐像素 luma 的 Float16 存储值（luma kernel 写入 `.g`/`.b` 时已经量化）。
    private func storedLuma(_ rgba: [Float16], width: Int, height: Int) -> [Double] {
        var out = [Double](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                out[y * width + x] = Double(Float16(luma(rgba, width: width, x: x, y: y)))
            }
        }
        return out
    }

    /// 参考 bounds：每个 texel 是 canvas 上 `[bx·q, (bx+1)·q) × [by·q, (by+1)·q)` 块的 luma min/max。
    private func referenceBounds(luma l: [Double], width w: Int, height h: Int, q: Int)
        -> (lo: [Double], hi: [Double], qW: Int, qH: Int) {
        let qW = max(1, (w + q - 1) / q), qH = max(1, (h + q - 1) / q)
        var lo = [Double](repeating: 0, count: qW * qH)
        var hi = [Double](repeating: 0, count: qW * qH)
        for by in 0..<qH {
            for bx in 0..<qW {
                var mn = Double.infinity, mx = -Double.infinity
                let x0 = bx * q, x1 = min(w, x0 + q)
                let y0 = by * q, y1 = min(h, y0 + q)
                for y in y0..<y1 {
                    for x in x0..<x1 {
                        let v = l[y * w + x]
                        mn = min(mn, v); mx = max(mx, v)
                    }
                }
                lo[by * qW + bx] = Double(Float16(mn))
                hi[by * qW + bx] = Double(Float16(mx))
            }
        }
        return (lo, hi, qW, qH)
    }

    /// Metal 归一化线性采样 + clamp_to_edge 的 CPU 镜像。
    private func bilinear(_ field: [Double], width: Int, height: Int,
                          _ u: Double, _ v: Double) -> Double {
        let fx = u * Double(width) - 0.5
        let fy = v * Double(height) - 0.5
        let ix = Int(floor(fx)), iy = Int(floor(fy))
        let tx = fx - Double(ix), ty = fy - Double(iy)
        func at(_ x: Int, _ y: Int) -> Double {
            field[min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)]
        }
        let top = at(ix, iy) * (1 - tx) + at(ix + 1, iy) * tx
        let bot = at(ix, iy + 1) * (1 - tx) + at(ix + 1, iy + 1) * tx
        return top * (1 - ty) + bot * ty
    }

    private func codeAllowance(_ I: Float, codes: Float) -> Float {
        let v = max(I, 0.0031308)
        return (codes / 255.0) / (0.4396 * pow(v, -0.5833))
    }

    // MARK: - 1. alignment and coverage

    /// 非整数档 q 必须是 p 的整数倍，且 bounds 网格按有效块宽 `b·p = q` 覆盖整个画布。
    func testNonIntegerScaleBlockIsAMultipleOfPlaneStrideAndCoversCanvas() throws {
        for S in auditScales {
            let conv = RenderGraph.sharpenScale(radius: 1.0, imageScale: S)
            let p = conv.planeStride
            let q = conv.block
            let b = max(1, q / p)
            let qW = max(1, (canvasWidth + q - 1) / q)
            let qH = max(1, (canvasHeight + q - 1) / q)
            print("802 · 几何 S=\(S) p=\(p) q=\(q) b=\(b) b·p=\(b * p) grid=\(qW)×\(qH)")
            XCTAssertEqual(q % p, 0,
                           "S=\(S): q=\(q) 不是 p=\(p) 的整数倍，kernel 实际块宽 b·p=\(b * p) 与 apply 的 q 错位")
            XCTAssertEqual(b * p, q, "S=\(S): b·p 必须等于 q")
            XCTAssertGreaterThanOrEqual(qW * (b * p), canvasWidth,
                                        "S=\(S): 水平方向 bounds 只覆盖 \(qW * (b * p))/\(canvasWidth) canvas px")
            XCTAssertGreaterThanOrEqual(qH * (b * p), canvasHeight,
                                        "S=\(S): 垂直方向 bounds 只覆盖 \(qH * (b * p))/\(canvasHeight) canvas px")
        }
        // 1:1 / 0.5 / 2 的既有取值不变。
        XCTAssertEqual(RenderGraph.sharpenScale(radius: 1, imageScale: 0.5).block, 2)
        XCTAssertEqual(RenderGraph.sharpenScale(radius: 1, imageScale: 1).block, 4)
        XCTAssertEqual(RenderGraph.sharpenScale(radius: 1, imageScale: 2).block, 8)
    }

    // MARK: - 2. pack bounds match per-block brute force

    func testPackBoundsMatchBruteForceBlocksAtNonIntegerScales() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let library = KernelLibrary(device: device)
        guard let queue = device.makeCommandQueue() else { throw XCTSkip("no command queue") }
        let lumaPass = try library.pipeline(file: "s3_10_sharpen", function: "s3_10_sharpen_luma")
        let packPass = try library.pipeline(file: "s3_10_sharpen", function: "s3_10_sharpen_pack")
        let w = canvasWidth, h = canvasHeight
        let rgba = makeSource(width: w, height: h)
        let stored = storedLuma(rgba, width: w, height: h)
        let src = try makeTexture(device, width: w, height: h)
        upload(rgba, to: src, width: w, height: h)

        for S in auditScales {
            let conv = RenderGraph.sharpenScale(radius: 1.0, imageScale: S)
            let p = conv.planeStride
            let q = conv.block
            let hw = max(1, (w + p - 1) / p), hh = max(1, (h + p - 1) / p)
            let qW = max(1, (w + q - 1) / q), qH = max(1, (h + q - 1) / q)
            let lum = try makeTexture(device, width: hw, height: hh)
            let bounds = try makeTexture(device, width: qW, height: qH)
            var params = params(width: w, height: h, conv: conv, amount: 1.5, detail: 0, masking: 0)
            let cb = try XCTUnwrap(queue.makeCommandBuffer())
            do {
                let e = try XCTUnwrap(cb.makeComputeCommandEncoder())
                e.setComputePipelineState(lumaPass)
                e.setTexture(src, index: 0)
                e.setTexture(lum, index: 1)
                e.setBytes(&params, length: MemoryLayout<ProbeSharpenParams>.stride, index: 0)
                dispatch(e, lumaPass, width: hw, height: hh)
                e.endEncoding()
            }
            do {
                let e = try XCTUnwrap(cb.makeComputeCommandEncoder())
                e.setComputePipelineState(packPass)
                e.setTexture(lum, index: 0)
                e.setTexture(bounds, index: 1)
                e.setBytes(&params, length: MemoryLayout<ProbeSharpenParams>.stride, index: 0)
                dispatch(e, packPass, width: qW, height: qH)
                e.endEncoding()
            }
            cb.commit()
            cb.waitUntilCompleted()
            XCTAssertNil(cb.error, "S=\(S): pack probe failed")

            let gpu = readback(bounds, width: qW, height: qH)
            let ref = referenceBounds(luma: stored, width: w, height: h, q: q)
            var worst = 0.0
            var first: String?
            for i in 0..<(qW * qH) {
                let gLo = Double(gpu[i * 4]), gHi = Double(gpu[i * 4 + 1])
                let dLo = abs(gLo - ref.lo[i]), dHi = abs(gHi - ref.hi[i])
                worst = max(worst, max(dLo, dHi))
                if max(dLo, dHi) > 0.004 && first == nil {
                    let bx = i % qW, by = i / qW
                    first = "texel(\(bx),\(by)) gpu=(\(gLo),\(gHi)) ref=(\(ref.lo[i]),\(ref.hi[i]))"
                }
            }
            print(String(format: "802 · pack S=%.2f p=%d q=%d %dx%d · 最大偏差 %.5f", S, p, q, qW, qH, worst))
            XCTAssertNil(first, "S=\(S): pack bounds 与逐块暴力不一致：\(first ?? "")")
        }
    }

    // MARK: - 3. apply limiter / negative clamp vs brute force

    func testApplyLimiterAndNegativeClampMatchBruteForceAtNonIntegerScales() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let library = KernelLibrary(device: device)
        guard let queue = device.makeCommandQueue() else { throw XCTSkip("no command queue") }
        let lumaPass = try library.pipeline(file: "s3_10_sharpen", function: "s3_10_sharpen_luma")
        let packPass = try library.pipeline(file: "s3_10_sharpen", function: "s3_10_sharpen_pack")
        let applyPass = try library.pipeline(file: "s3_10_sharpen", function: "s3_10_sharpen_apply")
        let w = canvasWidth, h = canvasHeight
        let rgba = makeSource(width: w, height: h)
        let stored = storedLuma(rgba, width: w, height: h)
        let src = try makeTexture(device, width: w, height: h)
        upload(rgba, to: src, width: w, height: h)
        // 常值 wide/fine：detail=0、masking=0 时 d = Gf − Gs，raw = ±A；mask 梯度恒为 0。
        let wideA = try makeTexture(device, width: 1, height: 1, fill: 0)
        let fineA = try makeTexture(device, width: 1, height: 1, fill: 1)
        let wideB = try makeTexture(device, width: 1, height: 1, fill: 1)
        let fineB = try makeTexture(device, width: 1, height: 1, fill: 0)

        for S in auditScales {
            let conv = RenderGraph.sharpenScale(radius: 1.0, imageScale: S)
            let p = conv.planeStride
            let q = conv.block
            let hw = max(1, (w + p - 1) / p), hh = max(1, (h + p - 1) / p)
            let qW = max(1, (w + q - 1) / q), qH = max(1, (h + q - 1) / q)
            let lum = try makeTexture(device, width: hw, height: hh)
            let bounds = try makeTexture(device, width: qW, height: qH)
            let dstPos = try makeTexture(device, width: w, height: h)
            let dstNeg = try makeTexture(device, width: w, height: h)
            var params = params(width: w, height: h, conv: conv, amount: 1.5, detail: 0, masking: 0)

            let cb1 = try XCTUnwrap(queue.makeCommandBuffer())
            do {
                let e = try XCTUnwrap(cb1.makeComputeCommandEncoder())
                e.setComputePipelineState(lumaPass)
                e.setTexture(src, index: 0)
                e.setTexture(lum, index: 1)
                e.setBytes(&params, length: MemoryLayout<ProbeSharpenParams>.stride, index: 0)
                dispatch(e, lumaPass, width: hw, height: hh)
                e.endEncoding()
            }
            do {
                let e = try XCTUnwrap(cb1.makeComputeCommandEncoder())
                e.setComputePipelineState(packPass)
                e.setTexture(lum, index: 0)
                e.setTexture(bounds, index: 1)
                e.setBytes(&params, length: MemoryLayout<ProbeSharpenParams>.stride, index: 0)
                dispatch(e, packPass, width: qW, height: qH)
                e.endEncoding()
            }
            do {
                let e = try XCTUnwrap(cb1.makeComputeCommandEncoder())
                e.setComputePipelineState(applyPass)
                e.setTexture(src, index: 0)
                e.setTexture(wideA, index: 1)
                e.setTexture(fineA, index: 2)
                e.setTexture(bounds, index: 3)
                e.setTexture(dstPos, index: 4)
                e.setBytes(&params, length: MemoryLayout<ProbeSharpenParams>.stride, index: 0)
                dispatch(e, applyPass, width: w, height: h)
                e.endEncoding()
            }
            do {
                let e = try XCTUnwrap(cb1.makeComputeCommandEncoder())
                e.setComputePipelineState(applyPass)
                e.setTexture(src, index: 0)
                e.setTexture(wideB, index: 1)
                e.setTexture(fineB, index: 2)
                e.setTexture(bounds, index: 3)
                e.setTexture(dstNeg, index: 4)
                e.setBytes(&params, length: MemoryLayout<ProbeSharpenParams>.stride, index: 0)
                dispatch(e, applyPass, width: w, height: h)
                e.endEncoding()
            }
            cb1.commit()
            cb1.waitUntilCompleted()
            XCTAssertNil(cb1.error, "S=\(S): apply probe failed")

            let refBounds = referenceBounds(luma: stored, width: w, height: h, q: q)
            let A = Float(1.5)
            for (label, dst, Ss, Gf) in [("正", dstPos, Float(0), Float(1)),
                                          ("负", dstNeg, Float(1), Float(0))] {
                let gpu = readback(dst, width: w, height: h)
                let raw = A * (Gf - Ss)
                var worst = 0.0
                var first: String?
                for y in 0..<h {
                    for x in 0..<w {
                        let i = (y * w + x) * 4
                        let pr = max(Float(rgba[i]), 0)
                        let pg = max(Float(rgba[i + 1]), 0)
                        let pb = max(Float(rgba[i + 2]), 0)
                        let I = pr * 0.2126 + pg * 0.7152 + pb * 0.0722
                        let u = (Double(x) + 0.5) / (Double(q) * Double(qW))
                        let v = (Double(y) + 0.5) / (Double(q) * Double(qH))
                        let loB = Float(bilinear(refBounds.lo, width: qW, height: qH, u, v))
                        let hiB = Float(bilinear(refBounds.hi, width: qW, height: qH, u, v))
                        let lo = min(loB, I), hi = max(hiB, I)
                        let allowance = A * (0.5 * max(hi - lo, 0))
                        _ = codeAllowance(I, codes: 8)
                        let delta = min(max(raw, max(-allowance, lo - I)), allowance)
                        let er = min(max(pr + delta, 0), 4)
                        let eg = min(max(pg + delta, 0), 4)
                        let eb = min(max(pb + delta, 0), 4)
                        let gr = Float(gpu[i]), gg = Float(gpu[i + 1]), gb = Float(gpu[i + 2])
                        let err = max(abs(gr - er), max(abs(gg - eg), abs(gb - eb)))
                        worst = max(worst, Double(err))
                        if err > 0.006 && first == nil {
                            first = "(\(x),\(y)) gpu=\(gr) ref=\(er) I=\(I) lo=\(lo) hi=\(hi) Δ=\(delta)"
                        }
                    }
                }
                print(String(format: "802 · apply %@ S=%.2f p=%d q=%d · 最大 |Δ| %.5f", label, S, p, q, worst))
                XCTAssertNil(first, "S=\(S) \(label)钳位与暴力参考不一致：\(first ?? "")")
            }
        }
    }
}
