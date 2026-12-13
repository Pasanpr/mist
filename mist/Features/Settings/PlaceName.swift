import CoreLocation
import SwiftUI

/// A short, human name for a coordinate ("Liberty Village", "Toronto"), looked up on demand.
struct PlaceName: View {
    let coordinate: GeoPoint
    var fallback = "Unknown place"

    @State private var name: String?

    var body: some View {
        Text(name ?? fallback)
            .task(id: coordinate) { name = await PlaceName.lookUp(coordinate) }
    }

    @MainActor private static var cache: [GeoPoint: String] = [:]

    @MainActor static func lookUp(_ coordinate: GeoPoint) async -> String? {
        if let cached = cache[coordinate] { return cached }
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        guard let placemark = try? await CLGeocoder().reverseGeocodeLocation(location).first else { return nil }
        let name = placemark.subLocality ?? placemark.locality ?? placemark.name
        cache[coordinate] = name
        return name
    }
}
