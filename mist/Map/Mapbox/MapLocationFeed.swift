import Combine
import CoreLocation
@_spi(Experimental) import MapboxMaps

/// Where the Mapbox map gets the blue dot from.
///
/// Mapbox's own provider keeps a best-accuracy `CLLocationManager` running for as long as the
/// map exists, background included: with Always permission that kept GPS on, held the blue
/// background indicator and stopped the app being suspended even while tracking was resting.
/// This one runs only while the app is in the foreground.
final class MapLocationFeed: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private let subject: CurrentValueSubject<[Location], Never>
    private var isRunning = false

    override init() {
        // The last known fix, so the dot shows straight away.
        subject = CurrentValueSubject(manager.location.map { [Location(clLocation: $0)] } ?? [])
        super.init()
        manager.delegate = self
    }

    var dataModel: LocationDataModel {
        LocationDataModel(location: subject.eraseToAnyPublisher())
    }

    /// Location updates on while the app is active, off otherwise.
    func setActive(_ active: Bool) {
        guard active != isRunning else { return }
        isRunning = active
        if active {
            manager.startUpdatingLocation()
        } else {
            manager.stopUpdatingLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        subject.send([Location(clLocation: latest)])
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {}
}
