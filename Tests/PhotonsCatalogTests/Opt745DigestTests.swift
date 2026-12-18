import XCTest
import Foundation
import Dispatch
import CryptoKit
import PhotonsCore
@testable import PhotonsCatalog

/// 745 — `sha256Hex` byte-table expansion and construction-time `ThumbKey.digest` caching.
final class Opt745DigestTests: XCTestCase {

    private func hash(_ c: Character) -> String { String(repeating: String(c), count: 64) }

    // MARK: - fixed vectors

    /// Vectors generated with `printf … | shasum -a 256`. Output must stay lowercase hex with
    /// leading zeros, byte-identical to the old `String(format: "%02x")` implementation.
    func testOpt745Sha256HexFixedVectors() {
        XCTAssertEqual(sha256Hex(""),
                       "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(sha256Hex("abc"),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")

        let previewKey = "thumb|v1|\(hash("a"))|t256|preview|-"
        XCTAssertEqual(sha256Hex(previewKey),
                       "febb42b73ceeae5659984dc4d85484f2b285cb3ce9258d5e160dca0c58fb1cb1")

        let graphKey = "thumb|v1|\(hash("a"))|t512|graph|"
            + "44136fa355b3678a1146ad16f7e8649e94fb4fc21fe77e8310c060f61caaff8a"
        XCTAssertEqual(sha256Hex(graphKey),
                       "74a29b4d892858ec57def70c039fcd884f2a79441ef723442fa1530b93a4c9f9")
    }

    // MARK: - ThumbKey.digest cache + equality/hash semantics

    func testOpt745ThumbKeyDigestMatchesSha256AndEqualityIgnoresCache() {
        let key = ThumbKey.preview(contentHash: hash("a"), tier: .t256)
        XCTAssertEqual(key.digest, sha256Hex(key.keyString))
        XCTAssertEqual(key.digest.count, 64)
        XCTAssertTrue(key.digest.allSatisfy { $0.isHexDigit && !$0.isUppercase })
        XCTAssertEqual(key.shard0, String(key.digest.prefix(2)))
        XCTAssertEqual(key.shard1, String(key.digest.dropFirst(2).prefix(2)))

        let rebuilt = ThumbKey(contentHash: hash("a"), tier: .t256, pipeline: .preview,
                               recipeDigest: "ignored-for-preview")
        XCTAssertEqual(key, rebuilt)
        XCTAssertEqual(key.keyString, rebuilt.keyString)
        XCTAssertEqual(key.digest, rebuilt.digest)

        var h1 = Hasher()
        key.hash(into: &h1)
        var h2 = Hasher()
        rebuilt.hash(into: &h2)
        XCTAssertEqual(h1.finalize(), h2.finalize(), "equal keys must hash identically")
        XCTAssertEqual(Set([key, rebuilt]).count, 1)

        let base = URL(fileURLWithPath: "/tmp/opt745-root", isDirectory: true)
        let path = key.relativePath(in: base)
        XCTAssertTrue(path.lastPathComponent.hasPrefix(key.digest))
        XCTAssertEqual(path.lastPathComponent, "\(key.digest).jpg")
        XCTAssertEqual(path.deletingLastPathComponent().lastPathComponent, key.shard1)

        let hd = ThumbKey.hd(contentHash: hash("a"), document: .neutral)
        XCTAssertEqual(hd.digest, sha256Hex(hd.keyString))
        XCTAssertEqual(hd.relativePath(in: base).lastPathComponent, "\(hd.digest).heic")
    }

    // MARK: - benchmark gate

    /// Old implementation kept verbatim as the in-process reference. Gated on PHOTONS_BENCH=1 so a
    /// busy CI machine cannot turn a timing assertion into a false red.
    func testOpt745Sha256HexBenchmark() throws {
        guard ProcessInfo.processInfo.environment["PHOTONS_BENCH"] != nil else {
            throw XCTSkip("set PHOTONS_BENCH=1 to run the opt745 micro-benchmark")
        }

        func oldSha256Hex(_ s: String) -> String {
            SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
        }

        let sample = ThumbKey.preview(contentHash: hash("a"), tier: .t256).keyString
        let iterations = 2_000
        let rounds = 5

        func measure(_ f: (String) -> String) -> Double {
            let start = DispatchTime.now().uptimeNanoseconds
            var checksum = 0
            for _ in 0..<iterations { checksum &+= f(sample).utf8.count }
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            XCTAssertEqual(checksum, 64 * iterations)
            return Double(elapsed) / Double(iterations) / 1_000.0
        }

        var oldSamples: [Double] = []
        var newSamples: [Double] = []
        for round in 0..<rounds {
            // Alternate order so either side can absorb warm-up/cache bias equally.
            if round.isMultiple(of: 2) {
                oldSamples.append(measure(oldSha256Hex))
                newSamples.append(measure(sha256Hex))
            } else {
                newSamples.append(measure(sha256Hex))
                oldSamples.append(measure(oldSha256Hex))
            }
        }
        let oldMedian = oldSamples.sorted()[rounds / 2]
        let newMedian = newSamples.sorted()[rounds / 2]
        print(String(format: "Opt745BENCH old=%.3f us/op new=%.3f us/op (%d iters x %d rounds, median)",
                     oldMedian, newMedian, iterations, rounds))
        XCTAssertLessThan(newMedian, oldMedian)
    }
}
