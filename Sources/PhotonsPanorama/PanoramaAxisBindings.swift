import Foundation

/// Frame numbers are indices into the ordered source list, just like manual shift readings.
public struct PanoramaAxisBindings: Equatable, Sendable {
    public enum Axis: String, CaseIterable, Sendable { case row, column }

    public private(set) var rows: [[Int]] = []
    public private(set) var columns: [[Int]] = []
    public init() {}
    public var isEmpty: Bool { rows.isEmpty && columns.isEmpty }
    public func groups(on axis: Axis) -> [[Int]] { axis == .row ? rows : columns }

    /// A frame in two groups on the same axis makes their union one mechanical constraint.
    public mutating func bind(_ frames: Set<Int>, on axis: Axis) {
        guard frames.count >= 2, frames.allSatisfy({ $0 >= 0 }) else { return }
        let current = groups(on: axis)
        let merged = current.filter { !frames.isDisjoint(with: $0) }.reduce(frames) { $0.union($1) }
        let groups = (current.filter { frames.isDisjoint(with: $0) } + [merged.sorted()])
            .sorted { $0[0] < $1[0] }
        if axis == .row { rows = groups } else { columns = groups }
    }

    public mutating func remove(_ group: [Int], on axis: Axis) {
        if axis == .row { rows.removeAll { $0 == group } }
        else { columns.removeAll { $0 == group } }
    }

    /// Ungrouped frames each retain their own coordinate. Frame zero fixes the common translation.
    func labels(on axis: Axis, count: Int) -> [Int] {
        var labels = Array(0..<count)
        for group in groups(on: axis) {
            for frame in group { labels[frame] = group[0] }
        }
        return labels
    }
}
