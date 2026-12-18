import XCTest
import Foundation
import PhotonsCore
@testable import PhotonsExport

/// 746 — `GainMapPixels.init` scalar locals + hoisted mode switch + Float16 sRGB EOTF table.
/// The table must match the direct function for every bit pattern, and the new pipeline must be
/// byte-identical to the old reference implementation for every mode and half-size setting.
final class Opt746GainMapTableTests: XCTestCase {

    private var benchmarks: Bool { ProcessInfo.processInfo.environment["PHOTONS_BENCH"] == "1" }

    // MARK: - table equivalence

    func testSrgbHalfTableMatchesDirectFunctionForAllPatterns() {
        let table = GainMapPixels.srgbHalfTable
        XCTAssertEqual(table.count, 65_536)
        for bits in 0..<65_536 {
            let expected = GainMapHEIC.srgbToLinear(Float(Float16(bitPattern: UInt16(bits))))
            let got = table[bits]
            if expected.isNaN {
                XCTAssertTrue(got.isNaN, "bit pattern \(bits) should be NaN")
            } else {
                XCTAssertEqual(got.bitPattern, expected.bitPattern, "bit pattern \(bits)")
            }
        }
    }

    // MARK: - old reference implementation (pre-746)

    private static func oldSrgbToLinear(_ v: Float) -> Float {
        v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    private static func oldLuma(_ rgb: [Float]) -> Float {
        0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2]
    }

    private static func oldIsoGain(hdr: Float, sdr: Float, logMax: Float) -> Float {
        let ratio = log2((hdr + GainMapHEIC.k) / (max(0, sdr) + GainMapHEIC.k))
        return min(max(ratio / logMax, 0), 1)
    }

    private static func oldAppleGain(ratio: Float, hdrMax: Float) -> Float {
        var r = (ratio - 1) / (hdrMax - 1)
        r = min(max(r, 0), 1)
        return r < 0.018 ? 4.5 * r : 1.099 * pow(r, 0.45) - 0.099
    }

    private static func oldEncode(_ v: Float) -> UInt8 {
        UInt8(min(max(v, 0), 1) * 255 + 0.5)
    }

    private static func oldReduce(_ src: [Float], w: Int, h: Int, channels: Int) -> [Float] {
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

    private func oldGainMapData(sdr: DisplayImage, linear: LinearPixels, headroom: Double,
                                mode: HDRExport.GainMap, halfSize: Bool) -> Data {
        let hdrMax = Float(max(1.0001, headroom))
        let logMax = log2(hdrMax)
        let w = sdr.width, h = sdr.height
        var full = [Float](repeating: 0, count: w * h * (mode == .iso ? 3 : 1))
        let channels = mode == .iso ? 3 : 1
        full.withUnsafeMutableBufferPointer { fullBuf in
            sdr.rgba.withUnsafeBufferPointer { sBuf in
                linear.rgba.withUnsafeBufferPointer { lBuf in
                    DispatchQueue.concurrentPerform(iterations: h) { y in
                        for x in 0..<w {
                            let o = (y * w + x) * 4
                            let s = (0..<3).map { Self.oldSrgbToLinear(Float(sBuf[o + $0])) }
                            let l = (0..<3).map { Float(lBuf[o + $0]) }
                            switch mode {
                            case .iso:
                                for c in 0..<3 {
                                    fullBuf[(y * w + x) * 3 + c] =
                                        Self.oldIsoGain(hdr: l[c], sdr: s[c], logMax: logMax)
                                }
                            case .mono:
                                let g = Self.oldIsoGain(hdr: Self.oldLuma(l), sdr: Self.oldLuma(s),
                                                        logMax: logMax)
                                fullBuf[y * w + x] = g
                            case .apple:
                                let hdrL = Self.oldLuma(l), sdrL = Self.oldLuma(s)
                                let ratio = sdrL <= 0 ? 1 : hdrL / sdrL
                                fullBuf[y * w + x] = Self.oldAppleGain(ratio: ratio, hdrMax: hdrMax)
                            }
                        }
                    }
                }
            }
        }
        let tw = halfSize ? max(1, w / 2) : w
        let th = halfSize ? max(1, h / 2) : h
        let reduced = halfSize ? Self.oldReduce(full, w: w, h: h, channels: channels) : full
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
                            buf[i * 4 + 1 + c] = Self.oldEncode(encodedPixels[i * 3 + c])
                        }
                    } else {
                        buf[i] = Self.oldEncode(encodedPixels[i])
                    }
                }
            }
        }
        return Data(bytes)
    }

    // MARK: - fixtures

    private func fixture(width: Int, height: Int) -> (sdr: DisplayImage, linear: LinearPixels) {
        var sdrRGBA = [Float16](repeating: 0, count: width * height * 4)
        var linearRGBA = [Float16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let o = (y * width + x) * 4
                let fx = Float(x) / Float(max(1, width - 1))
                let fy = Float(y) / Float(max(1, height - 1))
                // Include exact zeros, the piecewise boundary and a few negatives.
                let dark = (x % 11 == 0) ? Float(0) : Float(0.02 + 0.20 * fx)
                let mid = Float(0.04045) + 0.35 * fy
                sdrRGBA[o] = Float16(dark)
                sdrRGBA[o + 1] = Float16(mid)
                sdrRGBA[o + 2] = Float16((y % 13 == 0) ? -0.05 : 0.04 + 0.90 * (1 - fx))
                sdrRGBA[o + 3] = Float16(1)
                linearRGBA[o] = Float16(0.10 + 4.5 * fx)
                linearRGBA[o + 1] = Float16(0.05 + 3.0 * fy)
                linearRGBA[o + 2] = Float16(0.0 + 2.5 * fx * (1 - 0.5 * fy))
                linearRGBA[o + 3] = Float16(1)
            }
        }
        let sdr = DisplayImage(width: width, height: height, rgba: sdrRGBA,
                               primaries: .displayP3, bitDepth: 16)
        let linear = LinearPixels(width: width, height: height, rgba: linearRGBA,
                                  primaries: .displayP3)
        return (sdr, linear)
    }

    // MARK: - byte-for-byte old vs new

    func testOldVsNewByteIdenticalOnSyntheticFrames() throws {
        for (w, h) in [(17, 13), (36, 24)] {
            let (sdr, linear) = fixture(width: w, height: h)
            for mode in [HDRExport.GainMap.iso, .mono, .apple] {
                for halfSize in [false, true] {
                    let old = oldGainMapData(sdr: sdr, linear: linear, headroom: 4,
                                             mode: mode, halfSize: halfSize)
                    let new = try GainMapPixels(sdr: sdr, linear: linear, headroom: 4,
                                                mode: mode, halfSize: halfSize)
                    XCTAssertEqual(new.data, old,
                                   "mode \(mode) halfSize \(halfSize) size \(w)x\(h) must be byte-identical")
                }
            }
        }
    }

    // MARK: - benchmark gate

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

    func testOldVsNewPerformance() throws {
        let w = 1200, h = 900
        let (sdr, linear) = fixture(width: w, height: h)
        let mode = HDRExport.GainMap.iso

        // Warm up the table and both code paths.
        _ = oldGainMapData(sdr: sdr, linear: linear, headroom: 4, mode: mode, halfSize: false)
        _ = try GainMapPixels(sdr: sdr, linear: linear, headroom: 4, mode: mode, halfSize: false).data

        var oldTimes: [Double] = []
        var newTimes: [Double] = []
        let rounds = 5
        for r in 0..<rounds {
            if r % 2 == 0 {
                oldTimes.append(measure {
                    _ = oldGainMapData(sdr: sdr, linear: linear, headroom: 4,
                                       mode: mode, halfSize: false)
                })
                newTimes.append(try measure {
                    _ = try GainMapPixels(sdr: sdr, linear: linear, headroom: 4,
                                          mode: mode, halfSize: false).data
                })
            } else {
                newTimes.append(try measure {
                    _ = try GainMapPixels(sdr: sdr, linear: linear, headroom: 4,
                                          mode: mode, halfSize: false).data
                })
                oldTimes.append(measure {
                    _ = oldGainMapData(sdr: sdr, linear: linear, headroom: 4,
                                       mode: mode, halfSize: false)
                })
            }
        }
        let oldMs = median(oldTimes)
        let newMs = median(newTimes)
        print(String(format: "Opt746 bench 1200x900 iso: old %.2f ms, new %.2f ms", oldMs, newMs))
        if benchmarks {
            XCTAssertLessThan(newMs, oldMs, "new pipeline must be faster than old")
        }
    }
}
