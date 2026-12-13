import Foundation

/// Turns raw location samples into classified `TrackSegment`s (ARCHITECTURE.md §6.3).
///
/// - Drops inaccurate, duplicate and out-of-order samples, and anything moving faster than a car (flights).
/// - Classifies each sample's tier from motion activity, falling back to speed.
/// - Starts a new segment when the tier or trust changes, after a long time gap, or after a teleport.
/// - Emits a dwell when the user stays within a small radius long enough.
///
/// Segments are emitted as they close and whenever `flush()` is called, so progress is saved regularly.
/// After a flush the last point carries over, keeping the path continuous.
nonisolated struct SampleProcessor: Sendable {
    var config: MistConfig

    private(set) var acceptedCount = 0
    private(set) var rejectedCount = 0
    /// Tier of the most recent accepted sample.
    private(set) var currentTier: Tier?

    private struct OpenSegment {
        var tier: Tier
        var trust: UInt8
        var points: [TrackPoint]
        /// Points added since the segment was last emitted.
        var newPoints: Int
    }

    private var open: OpenSegment?
    private var lastAccepted: LocationSample?
    private var dwellAnchor: LocationSample?
    private var dwellEmitted = false

    init(config: MistConfig = .standard) {
        self.config = config
    }

    /// Feeds one sample. Returns any segments that were completed by it.
    mutating func process(_ sample: LocationSample, motion: MotionTimeline) -> [TrackSegment] {
        guard sample.horizontalAccuracy >= 0, sample.horizontalAccuracy <= config.maxAccuracyMeters else {
            rejectedCount += 1
            return []
        }

        var completed: [TrackSegment] = []
        var speed = sample.speed
        var breaksPath = false

        if let last = lastAccepted {
            let elapsed = sample.timestamp.timeIntervalSince(last.timestamp)
            guard elapsed > 0 else {
                rejectedCount += 1
                return []
            }
            let distance = last.coordinate.distance(to: sample.coordinate)
            let impliedSpeed = distance / elapsed
            if speed < 0, elapsed >= 1 { speed = impliedSpeed }

            // A jump we couldn't have travelled (e.g. the app was suspended during a flight):
            // keep the sample, but don't draw a line to it.
            if impliedSpeed > config.flightSpeedCutoff, distance > config.teleportMinimumMeters {
                breaksPath = true
            }
            if elapsed > config.maxSegmentTimeGap {
                breaksPath = true
            }
        }

        // Moving faster than a car: assume a flight and reveal nothing.
        if speed > config.flightSpeedCutoff {
            completed += closeOpenSegment()
            lastAccepted = sample
            dwellAnchor = nil
            rejectedCount += 1
            return completed
        }

        acceptedCount += 1
        let tier = classify(speed: speed, activity: motion.activity(at: sample.timestamp))
        let trust = sample.sourceTrust
        currentTier = tier

        if breaksPath {
            completed += closeOpenSegment()
        } else if let current = open, current.tier != tier || current.trust != trust {
            let carry = current.points.last!
            completed += closeOpenSegment()
            open = OpenSegment(tier: tier, trust: trust, points: [carry], newPoints: 0)
        }
        if open == nil {
            open = OpenSegment(tier: tier, trust: trust, points: [], newPoints: 0)
        }
        open!.points.append(sample.trackPoint)
        open!.newPoints += 1
        if open!.points.count >= config.maxPointsPerSegment {
            completed += flush()
        }

        if let dwell = detectDwell(sample, trust: trust) {
            completed.append(dwell)
        }

        lastAccepted = sample
        return completed
    }

    /// Emits the points gathered since the last flush, keeping the last one to continue the path.
    mutating func flush() -> [TrackSegment] {
        guard var current = open, current.newPoints > 0 else { return [] }
        let segment = TrackSegment(tier: current.tier, points: current.points, trust: current.trust)
        current.points = [current.points.last!]
        current.newPoints = 0
        open = current
        return [segment]
    }

    /// Forgets the path so far, so the next sample starts a new one (e.g. after a pause, which
    /// shouldn't be bridged by a straight line). Call `flush()` first to keep what was gathered.
    mutating func breakPath() {
        open = nil
        lastAccepted = nil
        dwellAnchor = nil
        dwellEmitted = false
    }

    /// A dwell segment for a completed system visit, if it was long and accurate enough.
    func dwellSegment(for visit: VisitSample, now: Date) -> TrackSegment? {
        guard visit.horizontalAccuracy >= 0, visit.horizontalAccuracy <= config.maxVisitAccuracyMeters,
              let arrival = visit.arrival else { return nil }
        let end = visit.departure ?? now
        guard end.timeIntervalSince(arrival) >= config.dwellMinimumDuration else { return nil }
        return TrackSegment(tier: .dwell, points: [TrackPoint(coordinate: visit.coordinate, timestamp: end)])
    }

    func classify(speed: Double, activity: MotionActivity?) -> Tier {
        if let tier = activity?.tier {
            // Motion can lag behind reality (e.g. still says "walking" after getting into a car).
            if tier != .transit, speed > config.motionOverrideSpeed { return .transit }
            return tier
        }
        // Without motion data, guess from speed; unknown speed gets the least generous tier.
        guard speed >= 0 else { return .transit }
        if speed <= config.footMaxSpeed { return .foot }
        if speed <= config.cycleMaxSpeed { return .cycle }
        return .transit
    }

    // MARK: - Private

    private mutating func closeOpenSegment() -> [TrackSegment] {
        defer { open = nil }
        return flush()
    }

    private mutating func detectDwell(_ sample: LocationSample, trust: UInt8) -> TrackSegment? {
        if let anchor = dwellAnchor,
           anchor.coordinate.distance(to: sample.coordinate) <= config.dwellRadiusMeters {
            guard !dwellEmitted,
                  sample.timestamp.timeIntervalSince(anchor.timestamp) >= config.dwellMinimumDuration else { return nil }
            dwellEmitted = true
            let point = TrackPoint(coordinate: anchor.coordinate, timestamp: sample.timestamp)
            return TrackSegment(tier: .dwell, points: [point], trust: trust)
        }
        dwellAnchor = sample
        dwellEmitted = false
        return nil
    }
}
