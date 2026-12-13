import Foundation
@testable import mist

nonisolated enum Places {
    static let cnTower = GeoPoint(latitude: 43.6426, longitude: -79.3871)
    static let empireState = GeoPoint(latitude: 40.7484, longitude: -73.9857)
    static let sydneyOperaHouse = GeoPoint(latitude: -33.8568, longitude: 151.2153)
    static let nullIsland = GeoPoint(latitude: 0, longitude: 0)
}

extension GeoPoint {
    /// A point offset by a local east/north distance in meters (fine for short distances).
    func offset(east: Double = 0, north: Double = 0) -> GeoPoint {
        let dLat = north / GeoPoint.earthRadius * 180 / .pi
        let dLon = east / (GeoPoint.earthRadius * cos(latitude * .pi / 180)) * 180 / .pi
        return GeoPoint(latitude: latitude + dLat, longitude: longitude + dLon)
    }

    /// Points every `step` meters from `self` to `end`, inclusive.
    func samples(to end: GeoPoint, every step: Double) -> [GeoPoint] {
        let count = max(1, Int((distance(to: end) / step).rounded(.up)))
        return (0...count).map { i in
            let t = Double(i) / Double(count)
            return GeoPoint(latitude: latitude + (end.latitude - latitude) * t,
                            longitude: longitude + (end.longitude - longitude) * t)
        }
    }
}

func isClose(_ a: Double, _ b: Double, tolerance: Double = 1e-9) -> Bool {
    abs(a - b) <= tolerance
}

func utc(_ string: String) -> Date {
    GPXParser.parseDate(string)!
}

extension TrackSegment {
    func shifted(by interval: TimeInterval) -> TrackSegment {
        var copy = self
        copy.points = points.map { TrackPoint(coordinate: $0.coordinate, timestamp: $0.timestamp + interval) }
        return copy
    }
}
