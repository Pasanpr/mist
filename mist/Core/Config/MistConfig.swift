import Foundation

/// Every tuning value in one place (ARCHITECTURE.md §12). All numbers are starting points to tune by feel.
nonisolated struct MistConfig: Sendable {
    // MARK: Decay

    /// How long a single visit keeps a cell clear before distance and repeat adjustments, in days.
    var baseDurationDays = TierValues<Double>(transit: 180, cycle: 365, foot: 730, dwell: 1_095)

    /// Distance-from-home multiplier control points; values are interpolated linearly between stops
    /// so there's no visible edge at a band boundary.
    var distanceStops: [DistanceStop] = [
        DistanceStop(meters: 0, multiplier: 0.5),
        DistanceStop(meters: 1_500, multiplier: 0.5),
        DistanceStop(meters: 3_000, multiplier: 1),
        DistanceStop(meters: 20_000, multiplier: 1),
        DistanceStop(meters: 40_000, multiplier: 3),
    ]

    /// Beyond this distance from home, revealed cells never fog over again.
    var neverDecayBeyondMeters: Double = 300_000

    /// `repeatBonus(n) = min(cap, 1 + slope × log2(n))`
    var repeatBonusSlope = 0.35
    var repeatBonusCap = 3.0

    /// Fraction of a cell's duration it stays fully clear before starting to haze over.
    var holdFraction = 0.6

    // MARK: Reveal

    /// How far you "see" around your path, in meters.
    var sightRadiusMeters = TierValues<Double>(transit: 15, cycle: 30, foot: 40, dwell: 50)

    /// Consecutive points further apart than this aren't joined by a line (a GPS gap, not a path).
    var maxGapMeters = TierValues<Double>(transit: 2_000, cycle: 500, foot: 250, dwell: 0)

    /// Touches of a cell closer together than this count as one visit.
    var visitDebounce: TimeInterval = 3 * 60 * 60

    // MARK: Location processing

    /// Samples with worse horizontal accuracy are dropped, in meters.
    var maxAccuracyMeters: Double = 50

    /// Above this speed we assume a flight and reveal nothing, in meters per second (150 km/h).
    var flightSpeedCutoff: Double = 150 / 3.6

    /// A jump this far, faster than `flightSpeedCutoff`, starts a new path instead of drawing a line.
    var teleportMinimumMeters: Double = 500

    /// Samples further apart in time than this aren't joined into one path.
    var maxSegmentTimeGap: TimeInterval = 5 * 60

    /// Open segments are emitted once they reach this many points.
    var maxPointsPerSegment = 200

    /// Speed fallbacks when there's no motion data, in meters per second.
    var footMaxSpeed: Double = 2.5
    var cycleMaxSpeed: Double = 7

    /// Faster than this, "walking" or "cycling" from CoreMotion is overridden to transit (≈32 km/h).
    var motionOverrideSpeed: Double = 9

    /// Staying within this radius for this long counts as a dwell.
    var dwellRadiusMeters: Double = 30
    var dwellMinimumDuration: TimeInterval = 10 * 60

    /// System visits less accurate than this are ignored, in meters.
    var maxVisitAccuracyMeters: Double = 100

    // MARK: Resting (ARCHITECTURE.md §6.2)

    /// After stopping, GPS turns off and a geofence this size watches for the user leaving.
    var restRadiusMeters: Double = 150
    /// How long the system must report the user as stationary before resting.
    var restAfterStationary: TimeInterval = 3 * 60
    /// The path missed between leaving a rest spot and the first GPS fix is drawn as a straight
    /// line when it's at most this long; further than that the gap stays open.
    var restBridgeMaxMeters: Double = 600

    // MARK: Home detection (ARCHITECTURE.md §9)

    /// Where the user is at this hour (local time) decides where they slept that night.
    var homeCheckHour = 3
    /// Recent nights looked at, and how many must be at the same place to suggest it as home.
    var homeNightsConsidered = 10
    var homeNightsRequired = 5
    /// Nights within this distance of each other count as the same place.
    var homeClusterRadiusMeters: Double = 150
    /// A suggestion this far from the current home means the user may have moved.
    var homeMovedDistanceMeters: Double = 1_000
    /// Stays older than this are forgotten.
    var stayRetentionDays = 30

    static let standard = MistConfig()
}

nonisolated struct DistanceStop: Sendable, Equatable {
    var meters: Double
    var multiplier: Double
}
