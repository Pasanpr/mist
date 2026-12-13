import CoreMotion

/// Wraps `CMMotionActivityManager`, keeping a timeline of recent activities for `SampleProcessor`.
final class MotionService {
    private let manager = CMMotionActivityManager()
    private(set) var timeline = MotionTimeline()
    private(set) var currentActivity: MotionActivity?
    var onChange: (() -> Void)?

    var isAvailable: Bool { CMMotionActivityManager.isActivityAvailable() }
    var authorizationStatus: CMAuthorizationStatus { CMMotionActivityManager.authorizationStatus() }

    /// Starts live updates (the first call shows the Motion & Fitness prompt) and backfills recent
    /// history, so samples delivered right after a background relaunch can still be classified.
    func start() {
        guard isAvailable else { return }
        let now = Date()
        manager.queryActivityStarting(from: now.addingTimeInterval(-6 * 3600), to: now, to: .main) { [weak self] activities, _ in
            guard let self else { return }
            for activity in activities ?? [] {
                self.timeline.record(MotionActivity(activity))
            }
            self.onChange?()
        }
        manager.startActivityUpdates(to: .main) { [weak self] activity in
            guard let self, let activity else { return }
            let converted = MotionActivity(activity)
            self.timeline.record(converted)
            self.timeline.prune(before: Date().addingTimeInterval(-6 * 3600))
            self.currentActivity = converted
            self.onChange?()
        }
    }

    func stop() {
        manager.stopActivityUpdates()
    }
}

extension MotionActivity {
    init(_ activity: CMMotionActivity) {
        let kind: Kind = if activity.automotive {
            .automotive
        } else if activity.cycling {
            .cycling
        } else if activity.running {
            .running
        } else if activity.walking {
            .walking
        } else if activity.stationary {
            .stationary
        } else {
            .unknown
        }
        let confidence: Confidence = switch activity.confidence {
        case .high: .high
        case .medium: .medium
        default: .low
        }
        self.init(start: activity.startDate, kind: kind, confidence: confidence)
    }
}
