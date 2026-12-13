import Foundation
import Testing
@testable import mist

/// A ~400 m walk east along King St W, Toronto, one point a minute.
let kingStreetWalkGPX = """
<?xml version="1.0" encoding="UTF-8"?>
<gpx version="1.1" creator="mist-tests" xmlns="http://www.topografix.com/GPX/1/1">
  <trk>
    <name>King St walk</name>
    <trkseg>
      <trkpt lat="43.6447" lon="-79.3950"><ele>90</ele><time>2026-06-01T12:00:00Z</time></trkpt>
      <trkpt lat="43.6447" lon="-79.3938"><time>2026-06-01T12:01:00.250Z</time></trkpt>
      <trkpt lat="43.6447" lon="-79.3925"><time>2026-06-01T12:02:00Z</time></trkpt>
      <trkpt lat="43.6447" lon="-79.3913"><time>2026-06-01T12:03:00Z</time></trkpt>
      <trkpt lat="43.6447" lon="-79.3900"><time>2026-06-01T12:04:00Z</time></trkpt>
    </trkseg>
  </trk>
</gpx>
"""

struct GPXParserTests {
    @Test func parsesTrackPointsWithTimes() throws {
        let segments = try GPXParser.parse(Data(kingStreetWalkGPX.utf8))
        #expect(segments.count == 1)
        #expect(segments[0].count == 5)
        #expect(segments[0][0].coordinate == GeoPoint(latitude: 43.6447, longitude: -79.3950))
        #expect(segments[0][0].timestamp == utc("2026-06-01T12:00:00Z"))
        #expect(segments[0][1].timestamp == utc("2026-06-01T12:01:00.250Z"))
    }

    @Test func keepsSegmentsSeparate() throws {
        let gpx = """
        <gpx><trk>
          <trkseg><trkpt lat="1" lon="2"><time>2026-01-01T00:00:00Z</time></trkpt></trkseg>
          <trkseg></trkseg>
          <trkseg><trkpt lat="3" lon="4"><time>2026-01-02T00:00:00Z</time></trkpt></trkseg>
        </trk></gpx>
        """
        let segments = try GPXParser.parse(Data(gpx.utf8))
        #expect(segments.map(\.count) == [1, 1])
        #expect(segments[1][0].coordinate.latitude == 3)
    }

    @Test func rejectsBadInput() {
        #expect(throws: GPXParser.Error.missingTimestamp) {
            try GPXParser.parse(Data(#"<gpx><trk><trkseg><trkpt lat="1" lon="2"/></trkseg></trk></gpx>"#.utf8))
        }
        #expect(throws: GPXParser.Error.invalidCoordinate) {
            try GPXParser.parse(Data(#"<gpx><trk><trkseg><trkpt lat="91" lon="2"/></trkseg></trk></gpx>"#.utf8))
        }
        #expect(throws: (any Error).self) {
            try GPXParser.parse(Data("<gpx><trk>".utf8))
        }
    }
}

struct RevealEngineTests {
    let engine = RevealEngine()

    func walk(tier: Tier = .foot, trust: UInt8 = Trust.full) throws -> TrackSegment {
        let points = try GPXParser.parse(Data(kingStreetWalkGPX.utf8))[0]
        return TrackSegment(tier: tier, points: points, trust: trust)
    }

    @Test func walkingRevealsTheStreet() throws {
        var map = FogMap()
        let segment = try walk()
        let touched = engine.reveal(segment, into: &map)

        // ~400 m × 80 m corridor of ~27.7 m cells ≈ 50 cells.
        #expect((35...70).contains(touched))
        #expect(map.cellCount == touched)
        #expect(!map.dirtyChunks.isEmpty)

        let day = FogCalendar.day(for: utc("2026-06-01T12:00:00Z"))
        for point in segment.points {
            let state = try #require(map[CellID(point.coordinate)])
            #expect(state.visitCount == 1)
            #expect(state.firstVisitDay == day)
            #expect(state.lastVisitDay(for: .foot) == day)
            #expect(state.lastVisitDay(for: .transit) == 0)
        }
    }

    @Test func walkingTheSameStreetCountsVisitsAfterTheDebounce() throws {
        var map = FogMap()
        let segment = try walk()
        engine.reveal(segment, into: &map)
        engine.reveal(segment.shifted(by: 3600), into: &map)
        #expect(map[CellID(segment.points[2].coordinate)]?.visitCount == 1)

        engine.reveal(segment.shifted(by: 5 * 3600), into: &map)
        #expect(map[CellID(segment.points[2].coordinate)]?.visitCount == 2)
    }

    @Test func outAndBackIsOneVisit() throws {
        var segment = try walk()
        let back = segment.points.reversed().enumerated().map { offset, point in
            TrackPoint(coordinate: point.coordinate, timestamp: utc("2026-06-01T12:05:00Z") + Double(offset) * 60)
        }
        segment.points += back
        var map = FogMap()
        engine.reveal(segment, into: &map)
        #expect(map[CellID(segment.points[0].coordinate)]?.visitCount == 1)
    }

    @Test func drivingRevealsANarrowerStrip() throws {
        let onFoot = engine.cells(for: try walk(tier: .foot)).count
        let inCar = engine.cells(for: try walk(tier: .transit)).count
        #expect(inCar < onFoot)
        #expect(inCar > 0)
    }

    @Test func gpsGapsAreNotJoined() {
        let start = Places.cnTower
        let end = start.offset(east: 5_000)
        let now = utc("2026-06-01T12:00:00Z")
        let segment = TrackSegment(tier: .foot, points: [
            TrackPoint(coordinate: start, timestamp: now),
            TrackPoint(coordinate: end, timestamp: now + 600),
        ])
        let cells = engine.cells(for: segment)
        #expect(cells[CellID(start)] == now)
        #expect(cells[CellID(end)] == now + 600)
        #expect(cells[CellID(start.offset(east: 2_500))] == nil)
        #expect(cells.count <= 24)
    }

    @Test func lingeringRevealsADwellCircle() {
        let now = utc("2026-06-01T12:00:00Z")
        let segment = TrackSegment(tier: .dwell, points: [TrackPoint(coordinate: Places.cnTower, timestamp: now)])
        var map = FogMap()
        let touched = engine.reveal(segment, into: &map)
        #expect(touched == Rasterizer.cells(around: Places.cnTower, radius: 50).count)
        #expect(map[CellID(Places.cnTower)]?.lastVisitDay(for: .dwell) == FogCalendar.day(for: now))
    }

    @Test func emptySegmentsRevealNothing() {
        var map = FogMap()
        #expect(engine.reveal(TrackSegment(tier: .foot, points: []), into: &map) == 0)
        #expect(map.dirtyChunks.isEmpty)
    }

    @Test func lowTrustIsRemembered() throws {
        var map = FogMap()
        engine.reveal(try walk(trust: Trust.low), into: &map)
        engine.reveal(try walk(trust: Trust.full).shifted(by: 86_400), into: &map)
        #expect(map[CellID(Places.cnTower.offset())]?.trust == nil) // not on the walk
        let onWalk = try walk().points[0].coordinate
        #expect(map[CellID(onWalk)]?.trust == Trust.low)
        #expect(map[CellID(onWalk)]?.visitCount == 2)
    }

    @Test func revealedWalkDecaysEndToEnd() throws {
        var map = FogMap()
        engine.reveal(try walk(), into: &map)
        let cell = CellID(try walk().points[2].coordinate)
        let state = try #require(map[cell])
        let model = DecayModel()
        let visit = FogCalendar.dayValue(for: utc("2026-06-01T12:00:00Z"))

        #expect(model.clarity(of: state, distanceFromHome: 10_000, today: visit + 30) == 1)
        #expect(model.clarity(of: state, distanceFromHome: 10_000, today: visit + 800) == 0)
        #expect(model.clarity(of: state, distanceFromHome: 1_000, today: visit + 400) == 0)
    }
}
