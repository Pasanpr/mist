import CoreLocation
import CoreMotion
import Observation
import os

/// Connects location and motion to the fog store: samples → `SampleProcessor` → `FogStore`.
///
/// Tracking is always on: there's nothing to remember to switch on. It starts on every launch,
/// including background relaunches by visit, significant-change or geofence events. The first
/// time the app is opened it asks for location permission, then for Always, which background
/// tracking needs.
///
/// To save power it alternates between moving (GPS on) and resting (GPS off, a geofence around
/// where the user stopped). A manual recording keeps GPS on until the user stops it
/// (ARCHITECTURE.md §6.2).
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
    /// Where the user stopped, while GPS is off.
    private(set) var restSpot: RestSpot?
    /// The manual recording in progress, if any.
    private(set) var recording: Recording?
    /// The most recent recording, once stopped.
    private(set) var lastRecording: Recording?

    /// A walk (or ride) the user chose to record. GPS stays on, even through short stops.
    struct Recording: Codable, Equatable {
        var start: Date
        var end: Date?
        var meters: Double = 0
        var lastPoint: GeoPoint?
    }

    enum Activity { case moving, resting, recording, paused }

    var activity: Activity {
        if isPaused { return .paused }
        if recording != nil { return .recording }
        return restSpot == nil ? .moving : .resting
    }

    let store: FogStore?
    let config: MistConfig
    let home: HomeStore

    // MARK: Private

    /// The Always prompt can only be shown once; after that the user has to use Settings.
    private static let askedForAlwaysKey = "askedForAlwaysLocation"
    private static let pausedUntilKey = "trackingPausedUntil"
    private static let restSpotKey = "trackingRestSpot"
    private static let recordingKey = "trackingRecording"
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
    @ObservationIgnored private var restTimer: Task<Void, Never>?
    /// The spot just left: the next good fix is joined to it, across the stretch GPS missed.
    @ObservationIgnored private var bridgeFrom: RestSpot?

    init(config: MistConfig = .standard) {
        self.config = config
        processor = SampleProcessor(config: config)
        home = HomeStore(config: config)
        pausedUntil = UserDefaults.standard.object(forKey: Tracker.pausedUntilKey) as? Date
        restSpot = Tracker.load(RestSpot.self, key: Tracker.restSpotKey)
        recording = Tracker.load(Recording.self, key: Tracker.recordingKey)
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
                self.scheduleRest()
            } else {
                self.restTimer?.cancel()
                self.home.endedStationary(at: Date(), location: self.lastSample?.coordinate)
            }
        }
        location.onLeftRestArea = { [weak self] in self?.leaveRest() }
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
        log.info("Start: authorization \(self.authorization.rawValue), resting \(self.restSpot != nil)")
        // A relaunch while resting keeps GPS off; the geofence wakes the app when the user leaves.
        location.start(resting: restSpot != nil && recording == nil)
        motion.start()
        refreshPermissions()
        if isPaused {
            location.pauseLiveUpdates()
            scheduleResume()
        } else if pausedUntil != nil {
            resume()
        }
        home.refreshSuggestion()
        #if DEBUG
        // The simulator never reports the user as stationary, so resting can't be tested there
        // without this: launch with `-MistRestSoon` to rest a few seconds after the first fix.
        if ProcessInfo.processInfo.arguments.contains("-MistRestSoon") {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(8))
                self?.rest()
            }
        }
        #endif
    }

    var isPaused: Bool {
        pausedUntil.map { $0 > Date() } ?? false
    }

    /// Stops recording until `date`. Visit and significant-change monitoring keep running so the
    /// app is woken to resume on time even if it's been closed.
    func pause(until date: Date) {
        flush()
        processor.breakPath()
        restTimer?.cancel()
        home.endedStationary(at: Date(), location: lastSample?.coordinate)
        restSpot = nil
        Tracker.save(RestSpot?.none, key: Tracker.restSpotKey)
        pausedUntil = date
        UserDefaults.standard.set(date, forKey: Tracker.pausedUntilKey)
        location.pauseLiveUpdates()
        scheduleResume()
    }

    func resume() {
        resumeTask?.cancel()
        pausedUntil = nil
        UserDefaults.standard.removeObject(forKey: Tracker.pausedUntilKey)
        restSpot = nil
        Tracker.save(RestSpot?.none, key: Tracker.restSpotKey)
        location.start()
    }

    // MARK: Resting

    /// Rests once the system has reported the user as stationary for a while.
    private func scheduleRest() {
        restTimer?.cancel()
        restTimer = Task { [weak self] in
            guard let delay = self?.config.restAfterStationary else { return }
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.isStationary else { return }
            self.rest()
        }
    }

    /// Turns GPS off and watches a geofence around where the user stopped. Only with Always
    /// permission: without it the app couldn't turn GPS back on from the background.
    func rest() {
        guard restSpot == nil, recording == nil, !isPaused, canTrackInBackground,
              let sample = lastSample, sample.horizontalAccuracy >= 0,
              sample.horizontalAccuracy <= config.restRadiusMeters else { return }
        flush()
        processor.breakPath()
        if !home.hasOpenStay {
            home.beganStationary(at: sample.coordinate, time: sample.timestamp)
        }
        let spot = RestSpot(center: sample.coordinate, since: Date())
        restSpot = spot
        Tracker.save(spot, key: Tracker.restSpotKey)
        location.rest(at: spot.center, radius: config.restRadiusMeters)
        log.info("Resting")
    }

    /// The user left their rest spot: GPS back on.
    private func leaveRest() {
        guard let spot = restSpot else { return }
        restTimer?.cancel()
        restSpot = nil
        Tracker.save(RestSpot?.none, key: Tracker.restSpotKey)
        bridgeFrom = spot
        isStationary = false
        home.endedStationary(at: Date(), location: spot.center)
        location.beginMoving()
        log.info("Moving")
    }

    // MARK: Recording

    /// Starts a manual recording: GPS stays on until `stopRecording()`.
    func startRecording() {
        guard recording == nil else { return }
        if isPaused { resume() }
        leaveRest()
        restTimer?.cancel()
        let started = Recording(start: Date(), lastPoint: lastSample?.coordinate)
        recording = started
        Tracker.save(started, key: Tracker.recordingKey)
        location.beginMoving()
    }

    func stopRecording() {
        guard var finished = recording else { return }
        flush()
        finished.end = Date()
        lastRecording = finished
        recording = nil
        Tracker.save(Recording?.none, key: Tracker.recordingKey)
        // Back to automatic: if the user is standing still, rest after the usual wait.
        if isStationary { scheduleRest() }
    }

    // MARK: Saved state

    private static func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func save<T: Encodable>(_ value: T?, key: String) {
        if let value, let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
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
        log.info("Authorization changed: was \(self.authorization.rawValue), now \(self.location.authorizationStatus.rawValue)")
        refreshPermissions()
        let isAuthorized = authorization == .authorizedAlways || authorization == .authorizedWhenInUse
        if isAuthorized && !wasAuthorized {
            // Restart now that location is allowed (still resting if that's where it left off),
            // then go straight on to asking for Always.
            location.start(resting: restSpot != nil && recording == nil)
            requestPermissionsIfNeeded()
        }
    }

    private func handle(_ sample: LocationSample) {
        guard !checkPause() else { return }
        if let spot = restSpot {
            // Resting: readings here come from significant-change monitoring. Only act on one that
            // shows the user has left; coarse readings shouldn't reveal anything.
            guard spot.hasLeft(given: sample, radius: config.restRadiusMeters) else { return }
            leaveRest()
        }
        if let spot = bridgeFrom, sample.horizontalAccuracy >= 0,
           sample.horizontalAccuracy <= config.maxAccuracyMeters {
            bridgeFrom = nil
            if let bridge = spot.bridge(to: sample, config: config) { pending.append(bridge) }
        }
        if home.hasOpenStay, !isStationary {
            // A fix after a stationary stretch the app slept through (or was closed during).
            home.endedStationary(at: sample.timestamp, location: sample.coordinate)
        }
        lastSample = sample
        let accepted = processor.acceptedCount
        let completed = processor.process(sample, motion: motion.timeline)
        pending += completed
        if processor.acceptedCount > accepted, var current = recording {
            if let last = current.lastPoint { current.meters += last.distance(to: sample.coordinate) }
            current.lastPoint = sample.coordinate
            recording = current
            Tracker.save(current, key: Tracker.recordingKey)
        }
        // Staying put long enough to count as a dwell is another reason to rest.
        if completed.contains(where: { $0.tier == .dwell }) {
            rest()
        }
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
        // A departure from where the user is resting: they've left, so GPS goes back on.
        if let spot = restSpot, visit.departure != nil,
           spot.center.distance(to: visit.coordinate) <= config.restRadiusMeters + max(visit.horizontalAccuracy, 0) {
            leaveRest()
        }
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
