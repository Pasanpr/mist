import Foundation
import Testing
@testable import mist

/// Samples moving east from `start`, one every `step` meters at `speed` m/s.
func samplesEast(from start: GeoPoint, count: Int, step: Double = 10, speed: Double,
                 startingAt t0: Date, accuracy: Double = 5, simulated: Bool = false) -> [LocationSample] {
    (0..<count).map { i in
        LocationSample(
            coordinate: start.offset(east: Double(i) * step),
            timestamp: t0 + Double(i) * step / max(speed, 0.1),
            horizontalAccuracy: accuracy,
            speed: speed,
            isSimulated: simulated
        )
    }
}

struct SampleProcessorTests {
    let t0 = utc("2026-06-01T12:00:00Z")
    let start = Places.cnTower
    let noMotion = MotionTimeline()

    func run(_ samples: [LocationSample], motion: MotionTimeline = MotionTimeline(),
             into processor: inout SampleProcessor) -> [TrackSegment] {
        samples.flatMap { processor.process($0, motion: motion) }
    }

    @Test func walkingBecomesOneFootSegment() {
        var processor = SampleProcessor()
        let completed = run(samplesEast(from: start, count: 10, speed: 1.4, startingAt: t0), into: &processor)
        #expect(completed.isEmpty)

        let flushed = processor.flush()
        #expect(flushed.count == 1)
        #expect(flushed[0].tier == .foot)
        #expect(flushed[0].points.count == 10)
        #expect(flushed[0].trust == Trust.full)
        #expect(processor.acceptedCount == 10)
    }

    @Test func inaccurateAndOutOfOrderSamplesAreDropped() {
        var processor = SampleProcessor()
        let good = samplesEast(from: start, count: 2, speed: 1.4, startingAt: t0)
        var tooVague = good[1]
        tooVague.horizontalAccuracy = 80
        var invalid = good[1]
        invalid.horizontalAccuracy = -1
        var stale = good[0]
        stale.timestamp = t0 - 60

        _ = run([good[0], tooVague, invalid, good[1], stale, good[1]], into: &processor)
        #expect(processor.acceptedCount == 2)
        #expect(processor.rejectedCount == 4)
        #expect(processor.flush().first?.points.count == 2)
    }

    @Test func changingTierSplitsTheSegmentWithoutAGap() {
        var processor = SampleProcessor()
        let walk = samplesEast(from: start, count: 5, speed: 1.4, startingAt: t0)
        let drive = samplesEast(from: start.offset(east: 60), count: 5, step: 100, speed: 15,
                                startingAt: walk.last!.timestamp + 10)
        let completed = run(walk + drive, into: &processor)

        #expect(completed.count == 1)
        #expect(completed[0].tier == .foot)
        #expect(completed[0].points.count == 5)

        let driving = processor.flush()
        #expect(driving.count == 1)
        #expect(driving[0].tier == .transit)
        #expect(driving[0].points.count == 6)
        #expect(driving[0].points.first == walk.last!.trackPoint)
    }

    @Test func motionActivityDecidesTheTier() {
        let processor = SampleProcessor()
        let cycling = MotionActivity(start: t0, kind: .cycling, confidence: .high)
        let walking = MotionActivity(start: t0, kind: .walking, confidence: .high)
        let still = MotionActivity(start: t0, kind: .stationary, confidence: .high)

        #expect(processor.classify(speed: 1.4, activity: cycling) == .cycle)
        #expect(processor.classify(speed: 4, activity: walking) == .foot)
        // Motion lags behind getting into a car.
        #expect(processor.classify(speed: 12, activity: walking) == .transit)
        // Stationary says nothing about movement, so speed decides.
        #expect(processor.classify(speed: 1, activity: still) == .foot)
    }

    @Test func speedIsTheFallbackWithoutMotion() {
        let processor = SampleProcessor()
        #expect(processor.classify(speed: -1, activity: nil) == .transit)
        #expect(processor.classify(speed: 1.4, activity: nil) == .foot)
        #expect(processor.classify(speed: 5, activity: nil) == .cycle)
        #expect(processor.classify(speed: 15, activity: nil) == .transit)
    }

    @Test func confidentMotionIsUsedForSamples() {
        var timeline = MotionTimeline()
        timeline.record(MotionActivity(start: t0 - 60, kind: .cycling, confidence: .high))
        var processor = SampleProcessor()
        _ = run(samplesEast(from: start, count: 3, speed: 1.4, startingAt: t0), motion: timeline, into: &processor)
        #expect(processor.flush().first?.tier == .cycle)
    }

    @Test func flightsRevealNothing() {
        var processor = SampleProcessor()
        let walk = samplesEast(from: start, count: 3, speed: 1.4, startingAt: t0)
        let flying = samplesEast(from: start.offset(east: 5_000), count: 5, step: 7_000, speed: 70,
                                 startingAt: t0 + 600)
        let landed = LocationSample(coordinate: Places.empireState, timestamp: t0 + 7_200,
                                    horizontalAccuracy: 5, speed: 1)

        let completed = run(walk + flying + [landed], into: &processor)
        #expect(completed.count == 1)
        #expect(completed[0].points.count == 3)

        let after = processor.flush()
        #expect(after.count == 1)
        #expect(after[0].points == [landed.trackPoint])
    }

    @Test func teleportsAndTimeGapsAreNotJoined() {
        var processor = SampleProcessor()
        let walk = samplesEast(from: start, count: 2, speed: 1.4, startingAt: t0)
        let teleport = LocationSample(coordinate: start.offset(east: 50_000), timestamp: walk[1].timestamp + 60,
                                      horizontalAccuracy: 5, speed: 1)
        let afterGap = LocationSample(coordinate: teleport.coordinate.offset(east: 100),
                                      timestamp: teleport.timestamp + 15 * 60, horizontalAccuracy: 5, speed: 1)

        let completed = run(walk + [teleport, afterGap], into: &processor)
        #expect(completed.map(\.points.count) == [2, 1])
        #expect(processor.flush().first?.points == [afterGap.trackPoint])
    }

    @Test func flushCarriesTheLastPointOver() {
        var processor = SampleProcessor()
        let walk = samplesEast(from: start, count: 5, speed: 1.4, startingAt: t0)
        _ = run(Array(walk[0..<3]), into: &processor)
        #expect(processor.flush().first?.points.count == 3)

        _ = run(Array(walk[3..<5]), into: &processor)
        let second = processor.flush()
        #expect(second.first?.points == [walk[2], walk[3], walk[4]].map(\.trackPoint))
        #expect(processor.flush().isEmpty)
    }

    @Test func longSegmentsAreEmittedAutomatically() {
        var config = MistConfig()
        config.maxPointsPerSegment = 50
        var processor = SampleProcessor(config: config)
        let completed = run(samplesEast(from: start, count: 120, speed: 1.4, startingAt: t0), into: &processor)
        #expect(completed.count == 2)
        #expect(completed.allSatisfy { $0.points.count == 50 })
    }

    @Test func lingeringEmitsOneDwell() {
        var processor = SampleProcessor()
        let lingering = (0...15).map { minute in
            LocationSample(coordinate: start.offset(east: Double(minute % 3) * 5), timestamp: t0 + Double(minute) * 60,
                           horizontalAccuracy: 10, speed: 0)
        }
        let dwells = run(lingering, into: &processor).filter { $0.tier == .dwell }
        #expect(dwells.count == 1)
        #expect(dwells.first?.points.first?.timestamp == t0 + 600)
    }

    @Test func visitsBecomeDwells() {
        let processor = SampleProcessor()
        func visit(arrival: Date?, departure: Date?, accuracy: Double = 30) -> VisitSample {
            VisitSample(coordinate: start, horizontalAccuracy: accuracy, arrival: arrival, departure: departure)
        }
        let now = t0 + 3_600

        #expect(processor.dwellSegment(for: visit(arrival: t0, departure: t0 + 1_800), now: now)?.tier == .dwell)
        #expect(processor.dwellSegment(for: visit(arrival: t0, departure: t0 + 300), now: now) == nil)
        #expect(processor.dwellSegment(for: visit(arrival: t0, departure: nil), now: now)?.points.first?.timestamp == now)
        #expect(processor.dwellSegment(for: visit(arrival: now - 60, departure: nil), now: now) == nil)
        #expect(processor.dwellSegment(for: visit(arrival: nil, departure: t0), now: now) == nil)
        #expect(processor.dwellSegment(for: visit(arrival: t0, departure: t0 + 1_800, accuracy: 500), now: now) == nil)
    }

    @Test func spoofedSamplesAreUntrustedAndKeptApart() {
        var processor = SampleProcessor()
        let real = samplesEast(from: start, count: 3, speed: 1.4, startingAt: t0)
        let spoofed = samplesEast(from: start.offset(east: 30), count: 3, speed: 1.4,
                                  startingAt: real.last!.timestamp + 7, simulated: true)
        let completed = run(real + spoofed, into: &processor)
        #expect(completed.count == 1)
        #expect(completed[0].trust == Trust.full)
        #expect(processor.flush().first?.trust == Trust.untrusted)
    }
}

extension TrackSegment: Equatable {
    public static func == (lhs: TrackSegment, rhs: TrackSegment) -> Bool {
        lhs.tier == rhs.tier && lhs.points == rhs.points && lhs.trust == rhs.trust
    }
}

struct MotionTimelineTests {
    let t0 = utc("2026-06-01T12:00:00Z")

    @Test func findsTheConfidentActivityInEffect() {
        var timeline = MotionTimeline()
        timeline.record(MotionActivity(start: t0, kind: .walking, confidence: .high))
        timeline.record(MotionActivity(start: t0 + 60, kind: .automotive, confidence: .low))
        timeline.record(MotionActivity(start: t0 + 120, kind: .cycling, confidence: .medium))

        #expect(timeline.activity(at: t0 - 1) == nil)
        #expect(timeline.activity(at: t0 + 90)?.kind == .walking)
        #expect(timeline.activity(at: t0 + 500)?.kind == .cycling)
    }

    @Test func keepsOrderAndSkipsDuplicates() {
        var timeline = MotionTimeline()
        let late = MotionActivity(start: t0 + 60, kind: .cycling, confidence: .high)
        let early = MotionActivity(start: t0, kind: .walking, confidence: .high)
        timeline.record(late)
        timeline.record(early)
        timeline.record(late)
        #expect(timeline.activities == [early, late])
    }

    @Test func pruningKeepsWhatIsStillInEffect() {
        var timeline = MotionTimeline()
        for (i, kind) in [MotionActivity.Kind.walking, .automotive, .walking].enumerated() {
            timeline.record(MotionActivity(start: t0 + Double(i) * 3_600, kind: kind, confidence: .high))
        }
        timeline.prune(before: t0 + 5_000)
        #expect(timeline.activities.map(\.kind) == [.automotive, .walking])
        #expect(timeline.activity(at: t0 + 5_000)?.kind == .automotive)
    }
}
