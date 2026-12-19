import Foundation
import CoreGraphics
import CoreImage

/// 790 — 全景自动裁切：在覆盖 mask 上求最大轴对齐无黑边矩形。
public struct RotationPanoramaCrop: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public enum RotationPanoramaAutoCrop {

    /// 由 mask 权重求画布内最大轴对齐、完全被覆盖的无黑边矩形（画布归一化分数，左上角原点）。
    /// nil 表示没有可用矩形（或输入不合法 / 面积低于阈值），调用方应退回整幅画布。
    public static func cropFraction(maskWidth: Int, maskHeight: Int, blendMasks: [Data],
                                    erodeFraction: Double = 0.005,
                                    minimumAreaFraction: Double = 0.10) -> RotationPanoramaCrop? {
        guard maskWidth > 0, maskHeight > 0, !blendMasks.isEmpty,
              erodeFraction.isFinite, minimumAreaFraction.isFinite else {
            return nil
        }
        let (pixelCount, overflow) = maskWidth.multipliedReportingOverflow(by: maskHeight)
        guard !overflow, pixelCount > 0 else { return nil }
        let (byteCount, bytesOverflow) = pixelCount.multipliedReportingOverflow(by: 4)
        guard !bytesOverflow else { return nil }
        for data in blendMasks {
            guard data.count == byteCount else { return nil }
        }

        // 1. 覆盖判定：sumW = Σ mask_i[p]；covered = sumW >= 0.999。
        var sums = [Float](repeating: 0, count: pixelCount)
        for data in blendMasks {
            data.withUnsafeBytes { raw in
                for p in 0..<pixelCount {
                    let offset = p * 4
                    let bits = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset,
                                                                      as: UInt32.self))
                    sums[p] += Float(bitPattern: bits)
                }
            }
        }
        var covered = [Bool](repeating: false, count: pixelCount)
        for p in 0..<pixelCount {
            covered[p] = sums[p] >= 0.999
        }

        // 2. 安全内缩：以像素为中心的 (2m+1)×(2m+1) 窗口必须全被覆盖（越界按未覆盖）。
        let longSide = Double(max(maskWidth, maskHeight))
        let rawMargin = (erodeFraction * longSide).rounded()
        let margin = max(1, Int(min(rawMargin, longSide)))
        var safe = [Bool](repeating: false, count: pixelCount)
        if maskWidth > 2 * margin && maskHeight > 2 * margin {
            let stride = maskWidth + 1
            var integral = [Int](repeating: 0, count: (maskWidth + 1) * (maskHeight + 1))
            for y in 0..<maskHeight {
                var rowSum = 0
                let rowBase = y * maskWidth
                let outPrev = y * stride
                let outCur = (y + 1) * stride
                for x in 0..<maskWidth {
                    if covered[rowBase + x] { rowSum += 1 }
                    integral[outCur + x + 1] = integral[outPrev + x + 1] + rowSum
                }
            }
            let needed = (2 * margin + 1) * (2 * margin + 1)
            for y in margin..<(maskHeight - margin) {
                let y0 = y - margin
                let y1 = y + margin + 1
                let top = y0 * stride
                let bottom = y1 * stride
                let rowBase = y * maskWidth
                for x in margin..<(maskWidth - margin) {
                    let x0 = x - margin
                    let x1 = x + margin + 1
                    let count = integral[bottom + x1] - integral[top + x1]
                        - integral[bottom + x0] + integral[top + x0]
                    if count == needed {
                        safe[rowBase + x] = true
                    }
                }
            }
        }

        // 3. 直方图单调栈：每行求以该行为底的最大全 1 矩形。
        var heights = [Int](repeating: 0, count: maskWidth)
        var stack = [Int]()
        stack.reserveCapacity(maskWidth + 1)
        var bestArea = 0
        var bestWidth = 0
        var bestHeight = 0
        var bestX0 = 0
        var bestY0 = Int.max
        for y in 0..<maskHeight {
            let rowBase = y * maskWidth
            for x in 0..<maskWidth {
                heights[x] = safe[rowBase + x] ? heights[x] + 1 : 0
            }
            stack.removeAll(keepingCapacity: true)
            for x in 0...maskWidth {
                let cur = x < maskWidth ? heights[x] : 0
                while let last = stack.last, heights[last] > cur {
                    let h = heights[last]
                    stack.removeLast()
                    let left = stack.last ?? -1
                    let w = x - left - 1
                    guard h > 0, w > 0 else { continue }
                    let x0 = left + 1
                    let y0 = y - h + 1
                    let area = h * w
                    var better = false
                    if area != bestArea {
                        better = area > bestArea
                    } else if w != bestWidth {
                        better = w > bestWidth
                    } else if y0 != bestY0 {
                        better = y0 < bestY0
                    } else {
                        better = x0 < bestX0
                    }
                    if better {
                        bestArea = area
                        bestWidth = w
                        bestHeight = h
                        bestX0 = x0
                        bestY0 = y0
                    }
                }
                if x < maskWidth {
                    stack.append(x)
                }
            }
        }

        guard bestArea > 0, bestWidth > 0, bestHeight > 0 else { return nil }
        let minimumArea = minimumAreaFraction * Double(maskWidth) * Double(maskHeight)
        guard Double(bestArea) >= minimumArea else { return nil }
        return RotationPanoramaCrop(x: Double(bestX0) / Double(maskWidth),
                                    y: Double(bestY0) / Double(maskHeight),
                                    width: Double(bestWidth) / Double(maskWidth),
                                    height: Double(bestHeight) / Double(maskHeight))
    }

    /// 把归一化 crop 向内取整到画布像素（左上角原点），越界/空 → nil。
    public static func pixelRect(_ crop: RotationPanoramaCrop, canvasWidth: Int,
                                 canvasHeight: Int) -> CGRect? {
        guard canvasWidth > 0, canvasHeight > 0 else { return nil }
        let values = [crop.x, crop.y, crop.width, crop.height]
        guard values.allSatisfy({ $0.isFinite }) else { return nil }
        let w = Double(canvasWidth)
        let h = Double(canvasHeight)
        let rawX0 = ceil(crop.x * w - 1e-9)
        let rawY0 = ceil(crop.y * h - 1e-9)
        let rawX1 = floor((crop.x + crop.width) * w + 1e-9)
        let rawY1 = floor((crop.y + crop.height) * h + 1e-9)
        let x0 = Int(min(w, max(0, rawX0)))
        let y0 = Int(min(h, max(0, rawY0)))
        let x1 = Int(min(w, max(0, rawX1)))
        let y1 = Int(min(h, max(0, rawY1)))
        guard x1 - x0 >= 1, y1 - y0 >= 1 else { return nil }
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// 按左上角像素矩形裁 CIImage：内部转换到 Core Image 左下原点坐标，裁后原点平移回 (0,0)。
    public static func croppedImage(_ image: CIImage, toTopLeftRect rect: CGRect) throws -> CIImage {
        let extent = image.extent
        guard extent.width.isFinite, extent.height.isFinite,
              extent.width > 0, extent.height > 0 else {
            throw PanoramaFailure("裁切图像范围无效")
        }
        let numbers = [rect.minX, rect.minY, rect.width, rect.height]
        guard numbers.allSatisfy({ $0.isFinite }) else {
            throw PanoramaFailure("裁切矩形数值无效")
        }
        guard numbers.allSatisfy({ abs($0 - $0.rounded()) <= 1e-9 }) else {
            throw PanoramaFailure("裁切矩形必须为整数像素")
        }
        guard rect.width >= 1, rect.height >= 1 else {
            throw PanoramaFailure("裁切矩形为空")
        }
        let width = extent.width
        let height = extent.height
        guard rect.minX >= 0, rect.minY >= 0,
              rect.maxX <= width, rect.maxY <= height else {
            throw PanoramaFailure("裁切矩形超出图像范围")
        }
        let normalized: CIImage
        if extent.origin == .zero {
            normalized = image
        } else {
            normalized = image.transformed(by: CGAffineTransform(translationX: -extent.origin.x,
                                                                 y: -extent.origin.y))
        }
        let ciRect = CGRect(x: rect.minX, y: height - rect.maxY,
                            width: rect.width, height: rect.height)
        return normalized.cropped(to: ciRect)
            .transformed(by: CGAffineTransform(translationX: -ciRect.minX, y: -ciRect.minY))
    }
}
