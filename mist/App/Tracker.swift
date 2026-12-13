import CoreLocation
import CoreMotion
import Observation
import os

/// Connects location and motion to the fog store: samples → `SampleProcessor` → `FogStore`.
///
/// Tracking is always on: there's nothing to remember to switch on. It starts on every launch,
/// including background relaunches by visit or significant-change monitoring, and pauses on its own
/// while the user is stationary. The first time the app is opened it asks for location
/// permission, then for Always, which background tracking needs.
@Observable
final class Tracker {
    // MARK: Observable state (also drives the debug panel)

    private(set) var authorization: CLAuthorizationStatus
    private(set) var hasFullAccuracy: Bool
    private(set) var motionAuthorization: CMAuthorizationStatus
    private(set) var isStationary = false
    private(set) var currentTier: Tier?
    private(set) var lastSample: LocationSample?
    private(set) var acceptedSamples = 0
    private(set) var rejectedSamples = 0
    private(set) var cellsTouchedThisSession = 0
    /// Increments after each save, so views know to reload cells.
    private(set) var storeVersion = 0
    private(set) var lastError: String?
    /// Tracking is paused until this time, if set.
    private(set) var pausedUntil: Date?

    let store: FogStore?
    let config: MistConfig
    let home: HomeStore

    // MARK: Private

    /// The Always prompt can only be shown once; after that the user has to use Settings.
    private static let askedForAlwaysKey = "askedForAlwaysLocation"
    private static let pausedUntilKey = "trackingPausedUntil"
    /// Pending segments are saved at least this often while moving.
    private static let flushInterval: TimeInterval = 20

    @ObservationIgnored private let location = LocationService()
    @ObservationIgnored private let motion = MotionService()
    @ObservationIgnored private var processor: SampleProcessor
    @ObservationIgnored private var pending: [TrackSegment] = []
    @ObservationIgnored private var lastFlush = Date()
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private let log = Logger(subsystem: "mist", category: "Tracker")
    @ObservationIgnored private var resumeTask: Task<Void, Never>?

    init(config: MistConfig = .standard) {
        self.config = config
        processor = SampleProcessor(config: config)
        home = HomeStore(config: config)
        pausedUntil = UserDefaults.standard.object(forKey: Tracker.pausedUntilKey) as? Date
        authorization = location.authorizationStatus
        hasFullAccuracy = location.hasFullAccuracy
        motionAuthorization = motion.authorizationStatus

        do {
            store = try FogStore(directory: FogStore.defaultDirectory())
        } catch {
            store = nil
            lastError = "Couldn't open fog storage: \(error.localizedDescription)"
        }

        location.onSample = { [weak self] in self?.handle($0) }
        location.onVisit = { [weak self] in self?.handle($0) }
        location.onStationaryChange = { [weak self] stationary in
            guard let self, stationary != self.isStationary else { return }
            self.isStationary = stationary
            if stationary {
                // Updates pause while stationary, so save the tail of the path now rather than later.
                self.flush()
                if let sample = self.lastSample, !self.isPaused {
                    self.home.beganStationary(at: sample.coordinate, time: sample.timestamp)
                }
            } else {
                self.home.endedStationary(at: Date(), location: self.lastSample?.coordinate)
            }
        }
        location.onAuthorizationChange = { [weak self] in self?.authorizationChanged() }
        motion.onChange = { [weak self] in self?.refreshPermissions() }
    }

    // MARK: Control

    /// Whether location access is enough to track in the background.
    var canTrackInBackground: Bool { authorization == .authorizedAlways }
    /// Whether location access has been refused, so nothing is tracked at all.
    var isLocationDenied: Bool { authorization == .denied || authorization == .restricted }

    /// Called at every launch. Starts tracking (it waits for permission if there isn't any yet).
    func start() {
        location.start()
        motion.start()
        refreshPermissions()
        if isPaused {
            location.pauseLiveUpdates()
            scheduleResume()
        } else if pausedUntil != nil {
            resume()
        }
        home.refreshSuggestion()
    }

    var isPaused: Bool {
        pausedUntil.map { $0 > Date() } ?? false
    }

    /// Stops recording until `date`. Visit and significant-change monitoring keep running so the
    /// app is woken to resume on time even if it's been closed.
    func pause(until date: Date) {
        flush()
        processor.breakPath()
        home.endedStationary(at: Date(), location: lastSample?.coordinate)
        pausedUntil = date
        UserDefaults.standard.set(date, forKey: Tracker.pausedUntilKey)
        location.pauseLiveUpdates()
        scheduleResume()
    }

    func resume() {
        resumeTask?.cancel()
        pausedUntil = nil
        UserDefaults.standard.removeObject(forKey: Tracker.pausedUntilKey)
        location.start()
    }

    /// Resumes on time while the app is running. If it's suspended instead, the next location
    /// event or launch notices the pause has ended.
    private func scheduleResume() {
        resumeTask?.cancel()
        guard let pausedUntil else { return }
        resumeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, pausedUntil.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            self?.resume()
        }
    }

    /// Ends an expired pause. Returns whether tracking is still paused.
    private func checkPause() -> Bool {
        guard pausedUntil != nil else { return false }
        if isPaused { return true }
        resume()
        return false
    }

    /// Asks for whatever location permission is still missing. Call when the app is on screen:
    /// the prompts can't appear while it's in the background.
    func requestPermissionsIfNeeded() {
        switch authorization {
        case .notDetermined:
            location.requestWhenInUseAuthorization()
        case .authorizedWhenInUse where !UserDefaults.standard.bool(forKey: Tracker.askedForAlwaysKey):
            UserDefaults.standard.set(true, forKey: Tracker.askedForAlwaysKey)
            location.requestAlwaysAuthorization()
        default:
            break
        }
    }

    /// Saves everything gathered so far. Call when the app moves to the background.
    func flush() {
        pending += processor.flush()
        lastFlush = Date()
        guard !pending.isEmpty, let store else { return }

        let segments = pending
        pending = []
        let engine = RevealEngine(config: config)
        let previous = saveTask
        // Chain saves so they land in order.
        saveTask = Task { [weak self] in
            await previous?.value
            do {
                let touched = try await store.reveal(segments, using: engine)
                self?.cellsTouchedThisSession += touched
                self?.storeVersion += 1
            } catch {
                self?.log.error("Saving fog failed: \(error.localizedDescription, privacy: .public)")
                self?.lastError = "Saving fog failed: \(error.localizedDescription)"
            }
        }
    }

    /// Erases everything Mist has stored: revealed cells, home and recent stays.
    func eraseAll() async {
        home.eraseAll()
        processor.breakPath()
        pending = []
        await saveTask?.value
        do {
            try await store?.deleteAll()
            storeVersion += 1
        } catch {
            lastError = "Erasing failed: \(error.localizedDescription)"
        }
    }

    // MARK: Handling input

    private func authorizationChanged() {
        let wasAuthorized = authorization == .authorizedAlways || authorization == .authorizedWhenInUse
        refreshPermissions()
        let isAuthorized = authorization == .authorizedAlways || authorization == .authorizedWhenInUse
        if isAuthorized && !wasAuthorized {
            // Restart live updates now that they're allowed, then go straight on to asking for Always.
            location.start()
            requestPermissionsIfNeeded()
        }
    }

    private func handle(_ sample: LocationSample) {
        guard !checkPause() else { return }
        if home.hasOpenStay, !isStationary {
            // A fix after a stationary stretch the app slept through (or was closed during).
            home.endedStationary(at: sample.timestamp, location: sample.coordinate)
        }
        lastSample = sample
        pending += processor.process(sample, motion: motion.timeline)
        acceptedSamples = processor.acceptedCount
        rejectedSamples = processor.rejectedCount

        if let tier = processor.currentTier, tier != currentTier {
            currentTier = tier
            location.setMode(LocationService.Mode(tier: tier))
        }
        if Date().timeIntervalSince(lastFlush) >= Tracker.flushInterval || pending.count >= 10 {
            flush()
        }
    }

    private func handle(_ visit: VisitSample) {
        guard !checkPause() else { return }
        if visit.horizontalAccuracy >= 0, visit.horizontalAccuracy <= config.maxVisitAccuracyMeters,
           let arrival = visit.arrival {
            home.record(Stay(coordinate: visit.coordinate, start: arrival, end: visit.departure ?? Date()))
        }
        guard let dwell = processor.dwellSegment(for: visit, now: Date()) else { return }
        pending.append(dwell)
        flush()
    }

    private func refreshPermissions() {
        authorization = location.authorizationStatus
        hasFullAccuracy = location.hasFullAccuracy
        motionAuthorization = motion.authorizationStatus
    }
}
