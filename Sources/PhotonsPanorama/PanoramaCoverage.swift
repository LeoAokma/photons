import CoreGraphics
import PhotonsCore

/// Coverage in the visible output's top-left coordinates, before any editor crop.
public struct PanoramaCoverage {
    public let missingFraction: Double
    public let editableCrop: CropRect?

    static func measure(_ plan: PanoramaPlan) -> Self? {
        let width = plan.maskWidth, height = plan.maskHeight
        guard plan.sources.count > 1, width > 0, height > 0,
              plan.ownership.count == width * height else { return nil }
        let visible = plan.lccState?.cropRect ?? CGRect(origin: .zero, size: plan.size)
        let grid = visible.applying(CGAffineTransform(scaleX: Double(width) / plan.size.width,
                                                      y: Double(height) / plan.size.height))
            .intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !grid.isNull, !grid.isEmpty else { return nil }
        let left = Int(floor(grid.minX)), top = Int(floor(grid.minY))
        let cols = Int(ceil(grid.maxX)) - left, rows = Int(ceil(grid.maxY)) - top
        var mask = [Bool](repeating: true, count: cols * rows)
        var missingArea = 0.0
        for row in 0..<rows {
            for col in 0..<cols where plan.ownership[(top + row) * width + left + col] < 0 {
                mask[row * cols + col] = false
                let cell = grid.intersection(CGRect(x: left + col, y: top + row, width: 1, height: 1))
                missingArea += cell.width * cell.height
            }
        }
        guard missingArea > 0 else { return nil }
        let rect = LCCCoverageRegion.largestRectangle(mask, width: cols, height: rows).flatMap { r -> CropRect? in
            // Leave one mask cell at internal edges for interpolation and fractional source placement.
            let x0 = r.minX == 0 ? grid.minX : Double(left) + r.minX + 1
            let y0 = r.minY == 0 ? grid.minY : Double(top) + r.minY + 1
            let x1 = Int(r.maxX) == cols ? grid.maxX : Double(left) + r.maxX - 1
            let y1 = Int(r.maxY) == rows ? grid.maxY : Double(top) + r.maxY - 1
            let crop = CropRect(left: (x0 - grid.minX) / grid.width, top: (y0 - grid.minY) / grid.height,
                                right: (x1 - grid.minX) / grid.width, bottom: (y1 - grid.minY) / grid.height)
            return crop.width >= 0.001 && crop.height >= 0.001 ? crop : nil
        }
        return Self(missingFraction: missingArea / (grid.width * grid.height), editableCrop: rect)
    }
}
