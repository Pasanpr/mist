import Foundation

/// A latitude/longitude pair in degrees (WGS84).
///
/// Core uses its own type rather than `CLLocationCoordinate2D` so the logic stays
/// free of CoreLocation and is trivially `Sendable` and `Hashable`.
nonisolated struct GeoPoint: Hashable, Sendable, Codable {
    var latitude: Double
    var longitude: Double

    init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    /// Mean Earth radius in meters (IUGG).
    static let earthRadius = 6_371_008.8

    /// Great-circle distance in meters (haversine).
    func distance(to other: GeoPoint) -> Double {
        let φ1 = latitude * .pi / 180
        let φ2 = other.latitude * .pi / 180
        let Δφ = φ2 - φ1
        let Δλ = (other.longitude - longitude) * .pi / 180
        let h = sin(Δφ / 2) * sin(Δφ / 2) + cos(φ1) * cos(φ2) * sin(Δλ / 2) * sin(Δλ / 2)
        return 2 * GeoPoint.earthRadius * asin(min(1, sqrt(h)))
    }
}
