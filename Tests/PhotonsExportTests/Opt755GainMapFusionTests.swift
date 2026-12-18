import XCTest
import Foundation
import PhotonsCore
@testable import PhotonsExport

/// 755 — `GainMapPixels.init` fuses gain → (halfSize) 2×2 box average → encode → final bytes
/// into one row-parallel pass writing directly into the output `Data` (no `full`/`reduced`
/// Float arrays and no `[UInt8]` copy). Must stay byte-identical to the pre-fusion pipeline.
final class Opt755GainMapFusionTests: XCTestCase {

    private var benchmarks: Bool { ProcessInfo.processInfo.environment["PHOTONS_BENCH"] == "1" }

    // MARK: - pre-fusion reference (post-746, pre-755)

    private static func refIsoGain(hdr: Float, sdr: Float, logMax: Float) -> Float {
        let ratio = log2((hdr + GainMapHEIC.k) / (max(0, sdr) + GainMapHEIC.k))
        return min(max(ratio / logMax, 0), 1)
    }

    private static func refAppleGain(ratio: Float, hdrMax: Float) -> Float {
        var r = (ratio - 1) / (hdrMax - 1)
        r = min(max(r, 0), 1)
        return r < 0.018 ? 4.5 * r : 1.099 * pow(r, 0.45) - 0.099
    }

    private static func refEncode(_ v: Float) -> UInt8 {
        UInt8(min(max(v, 0), 1) * 255 + 0.5)
    }

    private static func refReduce(_ src: [Float], w: Int, h: Int, channels: Int) -> [Float] {
        let tw = max(1, w / 2), th = max(1, h / 2)
        var out = [Float](repeating: 0, count: tw * th * channels)
        let srcBuf = src
        out.withUnsafeMutableBufferPointer { outBuf in
            DispatchQueue.concurrentPerform(iterations: th) { y in
                for x in 0..<tw {
                    for c in 0..<channels {
                        var sum: Float = 0, n: Float = 0
                        for dy in 0..<2 {
                            let yy = min(h - 1, y * 2 + dy)
                            for dx in 0..<2 {
                                let xx = min(w - 1, x * 2 + dx)
                                sum += srcBuf[(yy * w + xx) * channels + c]
                                n += 1
                            }
                        }
                        outBuf[(y * tw + x) * channels + c] = sum / n
                    }
                }
            }
        }
        return out
    }

    private func referenceGainMap(sdr: DisplayImage, linear: LinearPixels, headroom: Double,
                                  mode: HDRExport.GainMap,
                                  halfSize: Bool) -> (width: Int, height: Int,
                                                      channels: Int, data: Data) {
        let hdrMax = Float(max(1.0001, headroom))
        let logMax = log2(hdrMax)
        let w = sdr.width, h = sdr.height
        let channels = mode == .iso ? 3 : 1
        let srgbTable = GainMapPixels.srgbHalfTable
        var full = [Float](repeating: 0, count: w * h * channels)
        full.withUnsafeMutableBufferPointer { fullBuf in
            sdr.rgba.withUnsafeBufferPointer { sBuf in
                linear.rgba.withUnsafeBufferPointer { lBuf in
                    switch mode {
                    case .iso:
                        DispatchQueue.concurrentPerform(iterations: h) { y in
                            let rowBase = y * w
                            for x in 0..<w {
                                let o = (rowBase + x) * 4
                                let s0 = srgbTable[Int(sBuf[o].bitPattern)]
                                let s1 = srgbTable[Int(sBuf[o + 1].bitPattern)]
                                let s2 = srgbTable[Int(sBuf[o + 2].bitPattern)]
                                let l0 = Float(lBuf[o])
                                let l1 = Float(lBuf[o + 1])
                                let l2 = Float(lBuf[o + 2])
                                let i = (rowBase + x) * 3
                                fullBuf[i] = Self.refIsoGain(hdr: l0, sdr: s0, logMax: logMax)
                                fullBuf[i + 1] = Self.refIsoGain(hdr: l1, sdr: s1, logMax: logMax)
                                fullBuf[i + 2] = Self.refIsoGain(hdr: l2, sdr: s2, logMax: logMax)
                            }
                        }
                    case .mono:
                        DispatchQueue.concurrentPerform(iterations: h) { y in
                            let rowBase = y * w
                            for x in 0..<w {
                                let o = (rowBase + x) * 4
                                let s0 = srgbTable[Int(sBuf[o].bitPattern)]
                                let s1 = srgbTable[Int(sBuf[o + 1].bitPattern)]
                                let s2 = srgbTable[Int(sBuf[o + 2].bitPattern)]
                                let l0 = Float(lBuf[o])
                                let l1 = Float(lBuf[o + 1])
                                let l2 = Float(lBuf[o + 2])
                                let hdrL = 0.2126 * l0 + 0.7152 * l1 + 0.0722 * l2
                                let sdrL = 0.2126 * s0 + 0.7152 * s1 + 0.0722 * s2
                                fullBuf[rowBase + x] =
                                    Self.refIsoGain(hdr: hdrL, sdr: sdrL, logMax: logMax)
                            }
                        }
                    case .apple:
                        DispatchQueue.concurrentPerform(iterations: h) { y in
                            let rowBase = y * w
                            for x in 0..<w {
                                let o = (rowBase + x) * 4
                                let s0 = srgbTable[Int(sBuf[o].bitPattern)]
                                let s1 = srgbTable[Int(sBuf[o + 1].bitPattern)]
                                let s2 = srgbTable[Int(sBuf[o + 2].bitPattern)]
                                let l0 = Float(lBuf[o])
                                let l1 = Float(lBuf[o + 1])
                                let l2 = Float(lBuf[o + 2])
                                let hdrL = 0.2126 * l0 + 0.7152 * l1 + 0.0722 * l2
                                let sdrL = 0.2126 * s0 + 0.7152 * s1 + 0.0722 * s2
                                let ratio = sdrL <= 0 ? 1 : hdrL / sdrL
                                fullBuf[rowBase + x] =
                                    Self.refAppleGain(ratio: ratio, hdrMax: hdrMax)
                            }
                        }
                    }
                }
            }
        }
        let tw = halfSize ? max(1, w / 2) : w
        let th = halfSize ? max(1, h / 2) : h
        let reduced = halfSize ? Self.refReduce(full, w: w, h: h, channels: channels) : full
        let outChannels = channels == 3 ? 4 : 1
        var bytes = [UInt8](repeating: 0, count: tw * th * outChannels)
        let encodedPixels = reduced
        bytes.withUnsafeMutableBufferPointer { buf in
            DispatchQueue.concurrentPerform(iterations: th) { y in
                for x in 0..<tw {
                    let i = y * tw + x
                    if channels == 3 {
                        buf[i * 4] = 255
                        for c in 0..<3 {
                            buf[i * 4 + 1 + c] = Self.refEncode(encodedPixels[i * 3 + c])
                        }
                    } else {
                        buf[i] = Self.refEncode(encodedPixels[i])
                    }
                }
            }
        }
        return (tw, th, outChannels, Data(bytes))
    }

    // MARK: - fixtures

    private func fixture(width: Int, height: Int) -> (sdr: DisplayImage, linear: LinearPixels) {
        let sdrCycle: [Float] = [-0.10, -0.01, 0, 0.02, 0.04045, 0.20, 0.50, 0.80, 1.0, 1.35, 2.0]
        let linearCycle: [Float] = [0, 0.0001, 0.001, 0.10, 0.50, 1.0, 3.0, 10.0, 40.0, 200.0]
        var sdrRGBA = [Float16](repeating: 0, count: width * height * 4)
        var linearRGBA = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let o = (y * width + x) * 4
                let base = y * 7 + x * 3
                sdrRGBA[o] = Float16(sdrCycle[base % sdrCycle.count])
                sdrRGBA[o + 1] = Float16(sdrCycle[(base + 3) % sdrCycle.count])
                sdrRGBA[o + 2] = Float16(sdrCycle[(base + 6) % sdrCycle.count])
                sdrRGBA[o + 3] = Float16(1)
                linearRGBA[o] = Float16(linearCycle[base % linearCycle.count])
                linearRGBA[o + 1] = Float16(linearCycle[(base + 2) % linearCycle.count])
                linearRGBA[o + 2] = Float16(linearCycle[(base + 5) % linearCycle.count])
                linearRGBA[o + 3] = Float16(1)
            }
        }
        let sdr = DisplayImage(width: width, height: height, rgba: sdrRGBA,
                               primaries: .displayP3, bitDepth: 16)
        let linear = LinearPixels(width: width, height: height, rgba: linearRGBA,
                                  primaries: .displayP3)
        return (sdr, linear)
    }

    // MARK: - byte-for-byte equivalence

    func testFusedEqualsReferenceByteForByte() throws {
        let sizes: [(Int, Int)] = [(36, 24), (17, 13), (1, 1), (3, 2), (33, 9)]
        let modes: [HDRExport.GainMap] = [.iso, .mono, .apple]
        for (w, h) in sizes {
            let (sdr, linear) = fixture(width: w, height: h)
            for headroom in [4.0, 16.0] {
                for mode in modes {
                    for halfSize in [false, true] {
                        let ref = referenceGainMap(sdr: sdr, linear: linear, headroom: headroom,
                                                   mode: mode, halfSize: halfSize)
                        let got = try GainMapPixels(sdr: sdr, linear: linear, headroom: headroom,
                                                    mode: mode, halfSize: halfSize)
                        let label = "mode \(mode) halfSize \(halfSize) size \(w)x\(h) headroom \(headroom)"
                        XCTAssertEqual(got.width, ref.width, label)
                        XCTAssertEqual(got.height, ref.height, label)
                        XCTAssertEqual(got.channels, ref.channels, label)
                        XCTAssertEqual(got.data.count, ref.data.count, label)
                        var firstMismatch = -1
                        if got.data.count == ref.data.count {
                            firstMismatch = got.data.withUnsafeBytes { a in
                                ref.data.withUnsafeBytes { b in
                                    for i in 0..<a.count {
                                        if a[i] != b[i] { return i }
                                    }
                                    return -1
                                }
                            }
                        }
                        XCTAssertEqual(firstMismatch, -1,
                                       "byte mismatch at \(firstMismatch) for \(label)")
                    }
                }
            }
        }
    }

    // MARK: - benchmark gate (PHOTONS_BENCH=1)

    private func measure(_ body: () throws -> Void) rethrows -> Double {
        let t0 = DispatchTime.now().uptimeNanoseconds
        try body()
        let t1 = DispatchTime.now().uptimeNanoseconds
        return Double(t1 - t0) / 1_000_000
    }

    private func median(_ xs: [Double]) -> Double {
        let s = xs.sorted()
        return s[s.count / 2]
    }

    func testFusedFasterThanReference() throws {
        let w = 1200, h = 900
        let (sdr, linear) = fixture(width: w, height: h)
        let mode = HDRExport.GainMap.iso
        let halfSize = true

        // Warm up the table and both code paths.
        _ = referenceGainMap(sdr: sdr, linear: linear, headroom: 4, mode: mode, halfSize: halfSize)
        _ = try GainMapPixels(sdr: sdr, linear: linear, headroom: 4, mode: mode,
                              halfSize: halfSize).data

        var oldTimes: [Double] = []
        var newTimes: [Double] = []
        let rounds = 5
        for r in 0..<rounds {
            if r % 2 == 0 {
                oldTimes.append(measure {
                    _ = self.referenceGainMap(sdr: sdr, linear: linear, headroom: 4,
                                              mode: mode, halfSize: halfSize)
                })
                newTimes.append(try measure {
                    _ = try GainMapPixels(sdr: sdr, linear: linear, headroom: 4,
                                          mode: mode, halfSize: halfSize).data
                })
            } else {
                newTimes.append(try measure {
                    _ = try GainMapPixels(sdr: sdr, linear: linear, headroom: 4,
                                          mode: mode, halfSize: halfSize).data
                })
                oldTimes.append(measure {
                    _ = self.referenceGainMap(sdr: sdr, linear: linear, headroom: 4,
                                              mode: mode, halfSize: halfSize)
                })
            }
        }

        let tw = w / 2, th = h / 2
        let fullBytes = w * h * 3 * MemoryLayout<Float>.size
        let reducedBytes = tw * th * 3 * MemoryLayout<Float>.size
        let byteBytes = tw * th * 4
        let oldTempBytes = fullBytes + reducedBytes + byteBytes
        let newTempBytes = 0
        let oldMs = median(oldTimes)
        let newMs = median(newTimes)
        print(String(format: "Opt755 bench 1200x900 iso halfSize=true: old %.2f ms, new %.2f ms, old temp %d B, new temp %d B, out %d B",
                     oldMs, newMs, oldTempBytes, newTempBytes, byteBytes))
        if benchmarks {
            XCTAssertLessThan(newMs, oldMs, "fused pipeline must be faster than old")
        }
    }
}
