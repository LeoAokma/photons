import CryptoKit
import Foundation

/// Measured selection for one set of oriented plates in one measurement space.
/// The signature binds indices and depths to the original plate geometry and readings.
struct LCCOverlapSelection: Codable, Equatable {
    struct Edge: Codable, Equatable {
        let witness: Int
        let side: LCCOverlapEdge.Side
        let depths: [Double]
    }
    let signature: Data
    let plates: [[Edge]]

    static func signature(for samplers: [LCCSampler]) -> Data {
        var hash = SHA256()
        for sampler in samplers {
            let c = sampler.capture, grid = sampler.grid
            hash.update(data: Data(c.id.uuidString.utf8))
            hash.update(data: Data(grid.space.utf8))
            let geometry = [c.shiftX, c.shiftY, c.sensorWidth, c.sensorHeight,
                            Double(grid.channels.count), Double(grid.width), Double(grid.height)] + grid.x + grid.y
            let bits = geometry.map { $0.bitPattern.littleEndian }
            bits.withUnsafeBytes { hash.update(bufferPointer: $0) }
            hash.update(data: grid.values)
        }
        return Data(hash.finalize())
    }

    func resolve(_ samplers: [LCCSampler]) -> [[LCCOverlapEdge]]? {
        guard plates.count == samplers.count else { return nil }
        var result = [[LCCOverlapEdge]](repeating: [], count: plates.count)
        for (i, edges) in plates.enumerated() {
            for edge in edges {
                guard samplers.indices.contains(edge.witness), i != edge.witness,
                      let restored = LCCOverlapEdge(saved: edge, plate: samplers[i], witness: samplers[edge.witness])
                else { return nil }
                result[i].append(restored)
            }
        }
        return result
    }
}
