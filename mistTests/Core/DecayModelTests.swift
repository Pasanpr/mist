import Foundation
import Testing
@testable import mist

struct DecayModelTests {
    let model = DecayModel()
    /// 10 km from home: distance multiplier 1×.
    let inTown = 10_000.0

    func state(_ days: [Tier: UInt16], visits: UInt16 = 1) -> CellState {
        var state = CellState()
        for (tier, day) in days { state.lastVisitDay[Int(tier.rawValue)] = day }
        state.firstVisitDay = days.values.min() ?? 0
        state.visitCount = visits
        return state
    }

    @Test func unvisitedCellsAreFogged() {
        let evaluation = model.evaluate(CellState(), distanceFromHome: inTown, today: 5_000)
        #expect(evaluation == .unvisited)
    }

    @Test func walkStaysClearThenHazesOver() {
        let walked = state([.foot: 1_000])
        // Foot = 730 days; fully clear for 60% of that (438 days).
        #expect(model.clarity(of: walked, distanceFromHome: inTown, today: 1_000) == 1)
        #expect(model.clarity(of: walked, distanceFromHome: inTown, today: 1_438) == 1)
        #expect(isClose(model.clarity(of: walked, distanceFromHome: inTown, today: 1_584), 0.5, tolerance: 1e-6))
        #expect(model.clarity(of: walked, distanceFromHome: inTown, today: 1_730) == 0)
        #expect(model.evaluate(walked, distanceFromHome: inTown, today: 1_000).expiryDay == 1_730)
    }

    @Test func hazeOnlyEverThickens() {
        let walked = state([.foot: 1_000])
        let values = stride(from: 1_000.0, through: 1_800, by: 5).map {
            model.clarity(of: walked, distanceFromHome: inTown, today: $0)
        }
        #expect(zip(values, values.dropFirst()).allSatisfy { $0 >= $1 })
    }

    @Test func clockBeforeTheVisitCountsAsFresh() {
        #expect(model.clarity(of: state([.foot: 1_000]), distanceFromHome: inTown, today: 900) == 1)
    }

    @Test func fogReturnsSoonerNearHome() {
        let walked = state([.foot: 1_000])
        // 1 km from home: 0.5× → 365 days, so day 1300 is 82% through.
        #expect(model.clarity(of: walked, distanceFromHome: 1_000, today: 1_300) < 0.5)
        #expect(model.clarity(of: walked, distanceFromHome: inTown, today: 1_300) == 1)
    }

    @Test func farFromHomeNeverDecays() {
        let evaluation = model.evaluate(state([.transit: 1_000]), distanceFromHome: 500_000, today: 60_000)
        #expect(evaluation.clarity == 1)
        #expect(evaluation.expiryDay == .infinity)
    }

    @Test func distanceMultiplierInterpolatesBetweenStops() {
        #expect(model.distanceMultiplier(distanceFromHome: nil) == 1)
        #expect(model.distanceMultiplier(distanceFromHome: 0) == 0.5)
        #expect(model.distanceMultiplier(distanceFromHome: 1_500) == 0.5)
        #expect(isClose(model.distanceMultiplier(distanceFromHome: 2_250), 0.75))
        #expect(model.distanceMultiplier(distanceFromHome: 10_000) == 1)
        #expect(isClose(model.distanceMultiplier(distanceFromHome: 30_000), 2))
        #expect(model.distanceMultiplier(distanceFromHome: 100_000) == 3)
        #expect(model.distanceMultiplier(distanceFromHome: 300_000) == .infinity)
    }

    @Test func repeatVisitsBuyMoreTime() {
        #expect(model.repeatBonus(visitCount: 0) == 1)
        #expect(model.repeatBonus(visitCount: 1) == 1)
        #expect(isClose(model.repeatBonus(visitCount: 4), 1.7))
        #expect(isClose(model.repeatBonus(visitCount: 16), 2.4))
        #expect(model.repeatBonus(visitCount: 1_000) == 3)

        let once = state([.foot: 1_000], visits: 1)
        let often = state([.foot: 1_000], visits: 16)
        #expect(model.clarity(of: once, distanceFromHome: inTown, today: 1_700) < 0.1)
        #expect(model.clarity(of: often, distanceFromHome: inTown, today: 1_700) == 1)
    }

    @Test func drivingPastDoesNotShortenAWalk() {
        // Walked on day 1000, drove past on day 1300. Two visits → 1.35× bonus.
        // Walk expires at 1000 + 730 × 1.35 = 1985.5; drive at 1300 + 180 × 1.35 = 1543.
        let both = state([.foot: 1_000, .transit: 1_300], visits: 2)
        let evaluation = model.evaluate(both, distanceFromHome: inTown, today: 1_550)
        #expect(evaluation.governingTier == .foot)
        #expect(isClose(evaluation.expiryDay, 1_985.5))
        #expect(evaluation.clarity == 1)

        let droveOnly = state([.transit: 1_300], visits: 2)
        #expect(model.clarity(of: droveOnly, distanceFromHome: inTown, today: 1_550) == 0)
    }

    @Test func movingHouseMemorialisesTheOldNeighbourhood() {
        let localHaunt = state([.foot: 1_000], visits: 3)
        let today = 2_500.0
        // Measured from the old home (500 m away) it has long fogged over…
        #expect(model.clarity(of: localHaunt, distanceFromHome: 500, today: today) == 0)
        // …but from a new home 400 km away it's "far", so it stays clear.
        #expect(model.clarity(of: localHaunt, distanceFromHome: 400_000, today: today) == 1)
    }
}
