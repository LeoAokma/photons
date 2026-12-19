import Foundation
import PhotonsCore

/// An A/B comparison normally shares its RAW source. White balance and decoder-side
/// detail adjustments are already baked into that source, so those edits need a
/// separate as-shot development. Never let it evict the editor's active ladder.
final class ComparisonOriginal {
    struct Key: Equatable {
        let url: URL
        let photo: String
        let scale: Float
    }

    static func needsDevelopment(_ inputs: DecodeInputs) -> Bool {
        !inputs.whiteBalance.isAsShot || inputs.detail != .identity ||
        inputs.decoderVersionPolicy != .auto || inputs.decoderStoredVersion != nil
    }

    private let queue = DispatchQueue(label: "photons.loupe.compare.original", qos: .userInitiated)
    private let lock = NSLock()
    private var key: Key?
    private var graph: RenderGraph?
    private var serial = 0

    func clear() {
        lock.withLock {
            serial &+= 1
            key = nil
            graph = nil
        }
    }

    /// Called on the render queue. Coalesce divider drags, release the smaller
    /// source on refinement, and discard deliveries for a photo that went away.
    func prepare(_ requested: Key, completion: @escaping (Error?) -> Void) -> Bool {
        lock.lock()
        if key == requested {
            let ready = graph != nil
            lock.unlock()
            return ready
        }
        serial &+= 1
        let token = serial
        key = requested
        graph = nil
        lock.unlock()
        queue.async { [weak self] in
            guard let self, self.lock.withLock({ self.serial == token }) else { return }
            let result = Result { try Self.develop(requested) }
            let accepted = self.lock.withLock {
                guard self.serial == token else { return false }
                if case .success(let original) = result { self.graph = original }
                else { self.key = nil }
                return true
            }
            guard accepted else { return }
            switch result {
            case .success: completion(nil)
            case .failure(let error): completion(error)
            }
        }
        return false
    }

    /// Only synchronous single-frame callers may develop here. The live loupe
    /// schedules this on the worker above, including while the hand is moving.
    func source(_ requested: Key, allowDevelopment: Bool) throws -> RenderGraph? {
        if let ready = lock.withLock({ key == requested ? graph : nil }) { return ready }
        guard allowDevelopment else { return nil }
        let original = try Self.develop(requested)
        lock.withLock {
            serial &+= 1
            key = requested
            graph = original
        }
        return original
    }

    private static func develop(_ key: Key) throws -> RenderGraph {
        let rung = try LoupeController.develop(url: key.url, scale: key.scale, inputs: .asShot)
        return try RenderGraph(input: RenderInput(
            image: rung.image, identity: "\(key.photo)-original-s\(key.scale)",
            sourceURL: key.url, lensProfile: rung.lensProfile,
            asShotPair: rung.capabilities.asShotWhiteBalance), cacheBudgetBytes: 192 * 1024 * 1024)
    }
}
