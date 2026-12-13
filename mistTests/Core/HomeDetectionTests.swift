import Foundation
import Testing
@testable import mist

@Suite("Home detection")
struct HomeDetectionTests {
    let home = Places.cnTower
    let office = Places.cnTower.offset(east: 3_000)
    var detector: HomeDetector {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return HomeDetector(calendar: calendar)
    }

    /// A night at `place` from 22:00 on `day` to 07:00 the next morning (UTC).
    func night(_ day: Int, at place: GeoPoint) -> Stay {
        Stay(coordinate: place,
             start: utc(String(format: "2026-11-%02dT22:00:00Z", day)),
             end: utc(String(format: "2026-11-%02dT07:00:00Z", day + 1)))
    }

    let now = utc("2026-11-21T12:00:00Z")

    @Test func fiveNightsInOnePlaceMakeACandidate() throws {
        let stays = (14...18).map { night($0, at: home.offset(east: Double($0 % 3) * 20)) }
        let candidate = try #require(detector.candidate(from: stays, now: now))
        #expect(candidate.distance(to: home) < 40)
    }

    @Test func fourNightsAreNotEnough() {
        let stays = (16...19).map { night($0, at: home) }
        #expect(detector.candidate(from: stays, now: now) == nil)
    }

    @Test func onlyRecentNightsCount() {
        // Ten nights ago and earlier are outside the window.
        let stays = (1...8).map { night($0, at: home) }
        #expect(detector.candidate(from: stays, now: now) == nil)
    }

    @Test func daytimeStaysDontCount() {
        let days = (12...20).map { day in
            Stay(coordinate: office,
                 start: utc(String(format: "2026-11-%02dT09:00:00Z", day)),
                 end: utc(String(format: "2026-11-%02dT17:00:00Z", day)))
        }
        #expect(detector.candidate(from: days, now: now) == nil)
    }

    @Test func picksThePlaceWithMostNights() throws {
        let stays = (11...16).map { night($0, at: home) } + (17...20).map { night($0, at: office) }
        let candidate = try #require(detector.candidate(from: stays, now: now))
        #expect(candidate.distance(to: home) < 1)
    }

    @Test func lastNightCountsOnceItsPastTheCheckHour() {
        // At 02:00 the coming check (03:00) hasn't happened, so the window ends the night before.
        let early = utc("2026-11-21T02:00:00Z")
        let places = detector.sleepingPlaces(from: [night(20, at: home)], now: early)
        #expect(places.isEmpty)
        #expect(detector.sleepingPlaces(from: [night(20, at: home)], now: now) == [home])
    }

    @Test func stayLogMergesRepeatedVisits() {
        var log = StayLog()
        let arrival = utc("2026-11-20T22:00:00Z")
        log.record(Stay(coordinate: home, start: arrival, end: arrival.addingTimeInterval(60)))
        log.record(Stay(coordinate: home.offset(east: 10), start: arrival, end: arrival.addingTimeInterval(9 * 3600)))
        #expect(log.stays.count == 1)
        #expect(log.stays[0].end == arrival.addingTimeInterval(9 * 3600))

        log.prune(before: arrival.addingTimeInterval(10 * 3600))
        #expect(log.stays.isEmpty)
    }

    @Test func suggestionsDependOnTheCurrentHome() {
        #expect(HomeSuggestion.make(candidate: home, home: nil, declined: []) == .confirm(home))
        #expect(HomeSuggestion.make(candidate: home.offset(east: 200), home: home, declined: []) == nil)
        #expect(HomeSuggestion.make(candidate: office, home: home, declined: []) == .moved(office))
        #expect(HomeSuggestion.make(candidate: office, home: home, declined: [office.offset(north: 100)]) == nil)
        #expect(HomeSuggestion.make(candidate: nil, home: nil, declined: []) == nil)
    }
}
