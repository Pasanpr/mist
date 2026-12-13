import Foundation

/// Where the user stopped. While resting, GPS is off and a geofence around this spot watches for
/// them leaving (ARCHITECTURE.md §6.2).
nonisolated struct RestSpot: Codable, Equatable, Sendable {
    var center: GeoPoint
    var since: Date

    /// Whether a reading shows the user has left, even allowing for its inaccuracy. Coarse
    /// readings (cell towers, Wi-Fi) only count when they're clearly outside.
    func hasLeft(given sample: LocationSample, radius: Double) -> Bool {
        guard sample.horizontalAccuracy >= 0 else { return false }
        return center.distance(to: sample.coordinate) - sample.horizontalAccuracy > radius
    }

    /// A straight segment over the stretch missed between leaving and the first good GPS fix.
    /// It's the least generous tier at low trust, since the real route isn't known. Nil when the
    /// fix is too inaccurate, too far away to guess the route, or still inside the spot.
    func bridge(to sample: LocationSample, config: MistConfig = .standard) -> TrackSegment? {
        guard sample.horizontalAccuracy >= 0, sample.horizontalAccuracy <= config.maxAccuracyMeters else { return nil }
        let distance = center.distance(to: sample.coordinate)
        guard distance > config.dwellRadiusMeters, distance <= config.restBridgeMaxMeters else { return nil }
        let start = TrackPoint(coordinate: center, timestamp: sample.timestamp)
        return TrackSegment(tier: .transit, points: [start, sample.trackPoint], trust: min(Trust.low, sample.sourceTrust))
    }
}
