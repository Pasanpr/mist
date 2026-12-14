import MapKit
import SwiftUI

/// The map with fog drawn over it.
///
/// SwiftUI's `Map` can't show custom tile overlays, so this wraps `MKMapView`. Everything
/// map-SDK-specific is kept here and in `FogTileOverlay`; the fog itself comes from `FogTileRenderer`.
struct FogMapView: UIViewRepresentable {
    let store: FogStore
    let clarity: FogClarity
    /// Changes whenever new cells are saved.
    let storeVersion: Int
    let follow: MapFollow
    /// Whether the app is in the foreground: the user-location dot only runs then.
    let isActive: Bool

    /// How long the previous fog stays underneath a new one, so the swap never shows bare map.
    private static let handoverDelay: TimeInterval = 0.6

    func makeCoordinator() -> Coordinator {
        Coordinator(follow: follow)
    }

    func makeUIView(context: Context) -> MKMapView {
        let mapView = MKMapView()
        mapView.delegate = context.coordinator
        mapView.showsUserLocation = isActive
        // Points of interest draw above every overlay, so they'd poke through the fog.
        let configuration = MKStandardMapConfiguration(emphasisStyle: .muted)
        configuration.pointOfInterestFilter = .excludingAll
        mapView.preferredConfiguration = configuration
        mapView.setUserTrackingMode(.follow, animated: false)
        // North up, flat: fewer accidental rotations and tilts while pinching.
        mapView.isRotateEnabled = false
        mapView.isPitchEnabled = false
        mapView.showsCompass = false

        install(on: mapView, coordinator: context.coordinator)
        return mapView
    }

    func updateUIView(_ mapView: MKMapView, context: Context) {
        if mapView.showsUserLocation != isActive { mapView.showsUserLocation = isActive }
        if follow.recenterRequests != context.coordinator.handledRecenter {
            context.coordinator.handledRecenter = follow.recenterRequests
            mapView.setUserTrackingMode(.follow, animated: true)
        }
        let applied = context.coordinator.applied
        guard applied.today != clarity.today || applied.home != clarity.home || applied.version != storeVersion
        else { return }
        install(on: mapView, coordinator: context.coordinator)
    }

    /// Adds a fog overlay for the current inputs and retires the previous one shortly after,
    /// once the new tiles have had a chance to draw.
    private func install(on mapView: MKMapView, coordinator: Coordinator) {
        let overlay = FogTileOverlay(store: store, clarity: clarity)
        // Above labels: unexplored places shouldn't give away their street names.
        mapView.addOverlay(overlay, level: .aboveLabels)
        if let previous = coordinator.overlay {
            DispatchQueue.main.asyncAfter(deadline: .now() + FogMapView.handoverDelay) { [weak mapView] in
                mapView?.removeOverlay(previous)
            }
        }
        coordinator.overlay = overlay
        coordinator.applied = (clarity.today, clarity.home, storeVersion)
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var overlay: FogTileOverlay?
        var applied: (today: Double, home: GeoPoint?, version: Int) = (0, nil, 0)
        let follow: MapFollow
        var handledRecenter: Int

        init(follow: MapFollow) {
            self.follow = follow
            handledRecenter = follow.recenterRequests
        }

        func mapView(_ mapView: MKMapView, didChange mode: MKUserTrackingMode, animated: Bool) {
            follow.isFollowing = mode != .none
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
            guard let tiles = overlay as? FogTileOverlay else { return MKOverlayRenderer(overlay: overlay) }
            return MKTileOverlayRenderer(tileOverlay: tiles)
        }
    }
}
