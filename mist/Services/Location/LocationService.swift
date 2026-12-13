import CoreLocation

/// Wraps CoreLocation (ARCHITECTURE.md §6.1).
///
/// - `CLLocationUpdate.liveUpdates` for the actual path, kept alive in the background by a
///   `CLBackgroundActivitySession`. The system pauses it on its own while the user is stationary.
/// - Visit and significant-change monitoring (Always permission only): cheap signals that also
///   relaunch the app after the system terminates it.
final class LocationService: NSObject {
    enum Mode: Equatable {
        /// On foot or by bike.
        case fitness
        /// In a vehicle.
        case automotive

        init(tier: Tier) {
            self = tier == .transit ? .automotive : .fitness
        }
    }

    var onSample: ((LocationSample) -> Void)?
    var onVisit: ((VisitSample) -> Void)?
    var onAuthorizationChange: (() -> Void)?
    var onStationaryChange: ((Bool) -> Void)?

    private let manager = CLLocationManager()
    private var liveTask: Task<Void, Never>?
    private var backgroundSession: CLBackgroundActivitySession?
    private(set) var mode: Mode = .fitness
    private(set) var isRunning = false

    override init() {
        super.init()
        manager.delegate = self
    }

    var authorizationStatus: CLAuthorizationStatus { manager.authorizationStatus }
    var hasFullAccuracy: Bool { manager.accuracyAuthorization == .fullAccuracy }

    func requestWhenInUseAuthorization() {
        manager.requestWhenInUseAuthorization()
    }

    func requestAlwaysAuthorization() {
        manager.requestAlwaysAuthorization()
    }

    func start() {
        isRunning = true
        if backgroundSession == nil {
            backgroundSession = CLBackgroundActivitySession()
        }
        startLiveUpdates()
        updateMonitoring()
    }

    func stop() {
        isRunning = false
        liveTask?.cancel()
        liveTask = nil
        backgroundSession?.invalidate()
        backgroundSession = nil
        manager.stopMonitoringVisits()
        manager.stopMonitoringSignificantLocationChanges()
    }

    /// Stops the continuous GPS path (and the background session that keeps it alive) but keeps
    /// visit and significant-change monitoring, which cost little and wake the app to resume later.
    func pauseLiveUpdates() {
        liveTask?.cancel()
        liveTask = nil
        backgroundSession?.invalidate()
        backgroundSession = nil
    }

    /// Switches the live-update configuration to suit how the user is moving.
    func setMode(_ newMode: Mode) {
        guard newMode != mode else { return }
        mode = newMode
        if isRunning { startLiveUpdates() }
    }

    private func startLiveUpdates() {
        liveTask?.cancel()
        let configuration: CLLocationUpdate.LiveConfiguration = switch mode {
        case .fitness: .fitness
        case .automotive: .automotiveNavigation
        }
        liveTask = Task { [weak self] in
            do {
                for try await update in CLLocationUpdate.liveUpdates(configuration) {
                    guard let self, !Task.isCancelled else { return }
                    self.onStationaryChange?(update.isStationary)
                    if let location = update.location {
                        self.onSample?(LocationSample(location))
                    }
                }
            } catch {
                // The sequence only ends with an error on cancellation; nothing to recover.
            }
        }
    }

    /// Visits and significant changes only work (and only relaunch the app) with Always permission.
    private func updateMonitoring() {
        guard isRunning, authorizationStatus == .authorizedAlways else { return }
        manager.startMonitoringVisits()
        manager.startMonitoringSignificantLocationChanges()
    }
}

extension LocationService: CLLocationManagerDelegate {
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        updateMonitoring()
        onAuthorizationChange?()
    }

    func locationManager(_ manager: CLLocationManager, didVisit visit: CLVisit) {
        onVisit?(VisitSample(visit))
    }

    /// Significant-change updates. They're usually too coarse to pass filtering; their main job is
    /// waking the app so live updates resume.
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        for location in locations {
            onSample?(LocationSample(location))
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {}
}

extension LocationSample {
    init(_ location: CLLocation) {
        self.init(
            coordinate: GeoPoint(location.coordinate),
            timestamp: location.timestamp,
            horizontalAccuracy: location.horizontalAccuracy,
            speed: location.speed,
            isSimulated: location.sourceInformation?.isSimulatedBySoftware ?? false,
            isFromAccessory: location.sourceInformation?.isProducedByAccessory ?? false
        )
    }
}

extension VisitSample {
    init(_ visit: CLVisit) {
        self.init(
            coordinate: GeoPoint(visit.coordinate),
            horizontalAccuracy: visit.horizontalAccuracy,
            arrival: visit.arrivalDate == .distantPast ? nil : visit.arrivalDate,
            departure: visit.departureDate == .distantFuture ? nil : visit.departureDate
        )
    }
}

extension GeoPoint {
    init(_ coordinate: CLLocationCoordinate2D) {
        self.init(latitude: coordinate.latitude, longitude: coordinate.longitude)
    }

    var clCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}
