import MapKit
import SwiftUI

/// Pick a home by moving the map under a fixed pin.
struct HomePickerView: View {
    let initial: GeoPoint?
    let onPick: (GeoPoint) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var position: MapCameraPosition
    @State private var center: CLLocationCoordinate2D?

    init(initial: GeoPoint?, onPick: @escaping (GeoPoint) -> Void) {
        self.initial = initial
        self.onPick = onPick
        if let initial {
            _position = State(initialValue: .camera(MapCamera(centerCoordinate: initial.clCoordinate, distance: 1_500)))
        } else {
            _position = State(initialValue: .userLocation(fallback: .automatic))
        }
    }

    var body: some View {
        Map(position: $position) {
            UserAnnotation()
        }
        .mapControls { MapUserLocationButton() }
        .onMapCameraChange(frequency: .continuous) { context in
            center = context.region.center
        }
        .overlay {
            Image(systemName: "house.circle.fill")
                .font(.system(size: 40))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, .tint)
                .shadow(radius: 4)
                // The pin's point sits on the map centre.
                .offset(y: -20)
                .allowsHitTesting(false)
        }
        .navigationTitle("Choose home")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Set") {
                    guard let center else { return }
                    onPick(GeoPoint(latitude: center.latitude, longitude: center.longitude))
                    dismiss()
                }
                .disabled(center == nil)
            }
        }
    }
}
