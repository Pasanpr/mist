import Foundation

/// One raw location reading, stripped of CoreLocation types so processing stays testable.
nonisolated struct LocationSample: Sendable, Equatable {
    var coordinate: GeoPoint
    var timestamp: Date
    /// Radius of uncertainty in meters; negative means invalid.
    var horizontalAccuracy: Double
    /// Meters per second as reported by the device; negative means unknown.
    var speed: Double = -1
    /// `CLLocationSourceInformation.isSimulatedBySoftware` (Xcode, desktop spoofing tools).
    var isSimulated = false
    /// `CLLocationSourceInformation.isProducedByAccessory` (external GPS receivers).
    var isFromAccessory = false

    var trackPoint: TrackPoint {
        TrackPoint(coordinate: coordinate, timestamp: timestamp)
    }

    /// Trust implied by where the reading came from (ARCHITECTURE.md §10).
    var sourceTrust: UInt8 {
        isSimulated || isFromAccessory ? Trust.untrusted : Trust.full
    }
}

/// A place the system decided the user stayed at (`CLVisit`).
nonisolated struct VisitSample: Sendable, Equatable {
    var coordinate: GeoPoint
    var horizontalAccuracy: Double
    /// `nil` when unknown.
    var arrival: Date?
    /// `nil` while the user is still there.
    var departure: Date?
}
