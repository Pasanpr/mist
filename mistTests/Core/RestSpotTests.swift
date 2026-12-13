import Foundation
import Testing
@testable import mist

@Suite("Resting")
struct RestSpotTests {
    let spot = RestSpot(center: Places.cnTower, since: utc("2026-11-20T18:00:00Z"))
    let config = MistConfig.standard

    func sample(east: Double, accuracy: Double = 10, simulated: Bool = false) -> LocationSample {
        LocationSample(coordinate: Places.cnTower.offset(east: east), timestamp: utc("2026-11-20T20:00:00Z"),
                       horizontalAccuracy: accuracy, isSimulated: simulated)
    }

    @Test func leavingNeedsToBeClearlyOutside() {
        #expect(!spot.hasLeft(given: sample(east: 100), radius: 150))
        #expect(spot.hasLeft(given: sample(east: 200), radius: 150))
        // A coarse reading 400 m away could still be inside.
        #expect(!spot.hasLeft(given: sample(east: 400, accuracy: 300), radius: 150))
        #expect(spot.hasLeft(given: sample(east: 1_000, accuracy: 300), radius: 150))
        #expect(!spot.hasLeft(given: sample(east: 1_000, accuracy: -1), radius: 150))
    }

    @Test func bridgeIsAStraightLowTrustTransitLine() throws {
        let fix = sample(east: 250)
        let bridge = try #require(spot.bridge(to: fix, config: config))
        #expect(bridge.tier == .transit)
        #expect(bridge.trust == Trust.low)
        #expect(bridge.points.count == 2)
        #expect(bridge.points[0].coordinate == Places.cnTower)
        #expect(bridge.points[1].coordinate == fix.coordinate)
    }

    @Test func noBridgeWhenTooFarTooCloseOrTooVague() {
        #expect(spot.bridge(to: sample(east: 2_000), config: config) == nil)
        #expect(spot.bridge(to: sample(east: 10), config: config) == nil)
        #expect(spot.bridge(to: sample(east: 250, accuracy: 500), config: config) == nil)
    }

    @Test func simulatedFixesStayUntrusted() throws {
        let bridge = try #require(spot.bridge(to: sample(east: 250, simulated: true), config: config))
        #expect(bridge.trust == Trust.untrusted)
    }
}
