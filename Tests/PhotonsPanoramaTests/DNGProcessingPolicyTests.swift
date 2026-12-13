import XCTest
@testable import PhotonsPanorama

final class DNGProcessingPolicyTests: XCTestCase {
    func testPolicyTracksCPUAndPowerAndHonorsPressure() {
        func workers(_ policy: DNGProcessingPolicy, plugged: Bool = true, cores: Int = 18, gb: UInt64 = 48,
                     low: Bool = false, heat: ProcessInfo.ThermalState = .nominal) -> Int {
            policy.workers(processors: cores, memory: gb << 30, externalPower: plugged, lowPower: low, thermal: heat)
        }
        XCTAssertEqual(workers(.automatic), 12)
        XCTAssertEqual(workers(.responsive), 18)
        XCTAssertEqual(workers(.economical), 2)
        XCTAssertEqual(workers(.automatic, cores: 8), 5)
        XCTAssertEqual(workers(.responsive, gb: 4), 4)
        XCTAssertEqual(workers(.responsive, cores: 64), 24)
        for policy in DNGProcessingPolicy.allCases {
            XCTAssertEqual(workers(policy, plugged: false), workers(policy) / 2)
            XCTAssertLessThan(workers(policy, heat: .fair), workers(policy))
            XCTAssertEqual(workers(policy, low: true), 1)
            XCTAssertEqual(workers(policy, heat: .serious), 1)
            XCTAssertEqual(workers(policy, heat: .critical), 1)
            XCTAssertEqual(workers(policy, plugged: false, cores: 1, gb: 0), 1)
        }
    }
}
