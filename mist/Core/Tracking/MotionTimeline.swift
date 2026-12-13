import Foundation

/// A motion classification from CoreMotion. Each one stays in effect until the next one starts.
nonisolated struct MotionActivity: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        case stationary, walking, running, cycling, automotive, unknown
    }

    enum Confidence: Int, Sendable, Comparable {
        case low, medium, high

        static func < (lhs: Confidence, rhs: Confidence) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    var start: Date
    var kind: Kind
    var confidence: Confidence

    /// The reveal tier this activity implies, or `nil` when it says nothing about how you move.
    var tier: Tier? {
        switch kind {
        case .walking, .running: .foot
        case .cycling: .cycle
        case .automotive: .transit
        case .stationary, .unknown: nil
        }
    }
}

/// Recent motion activities, ordered by start time, for classifying location samples.
nonisolated struct MotionTimeline: Sendable {
    private(set) var activities: [MotionActivity] = []
    var minimumConfidence: MotionActivity.Confidence = .medium

    mutating func record(_ activity: MotionActivity) {
        // Usually appended in order; backfilled history may arrive out of order.
        let index = activities.lastIndex { $0.start <= activity.start }.map { $0 + 1 } ?? 0
        if index > 0, activities[index - 1] == activity { return }
        activities.insert(activity, at: index)
    }

    /// The most recent sufficiently confident activity that started at or before `date`.
    func activity(at date: Date) -> MotionActivity? {
        activities.last { $0.start <= date && $0.confidence >= minimumConfidence }
    }

    /// Drops history older than `date`, keeping whatever was still in effect at `date`.
    mutating func prune(before date: Date) {
        guard let keep = activities.lastIndex(where: { $0.start <= date && $0.confidence >= minimumConfidence })
        else { return }
        activities.removeFirst(keep)
    }
}
