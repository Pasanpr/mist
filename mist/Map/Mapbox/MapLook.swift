@_spi(Experimental) import MapboxMaps
import UIKit

/// Trial looks for the Mapbox base map, each paired with a fog colour that suits it.
/// Every look sets the same keys, so switching never leaves a setting from the previous look behind.
enum MapLook: String, CaseIterable, Identifiable {
    static let storageKey = "mapLook"

    case dusk, ink, parchment, blueprint, moss, toyTown

    var id: Self { self }

    var name: String {
        switch self {
        case .dusk: "Dusk"
        case .ink: "Ink"
        case .parchment: "Sepia"
        case .blueprint: "Blueprint"
        case .moss: "Moss"
        case .toyTown: "Toy"
        }
    }

    /// Camera tilt in degrees. Only the 3D look tilts.
    var pitch: Double {
        self == .toyTown ? 55 : 0
    }

    /// Whether buildings, trees and landmarks are drawn in 3D. They're clipped away under the fog.
    var shows3D: Bool {
        self == .toyTown
    }

    /// The full style. Applied with a full reload, so settings from the previous look never linger.
    var style: MapStyle {
        var config: JSONObject = [
            "showPointOfInterestLabels": .boolean(false),
            "showTransitLabels": .boolean(false),
            "show3dObjects": .boolean(shows3D),
        ]
        func set(_ values: [String: String]) {
            for (key, value) in values { config[key] = .string(value) }
        }
        switch self {
        case .dusk:
            // Mapbox's own dusk lighting, colours faded.
            set(["theme": "faded", "lightPreset": "dusk"])
        case .ink:
            // Black ink on off-white paper: explored streets appear as ink lines.
            set(["theme": "monochrome", "lightPreset": "day"])
            set(colors(land: "#f4f1ea", water: "#d9d6cf", green: "#e8e5dc", roads: "#4a4a4a",
                       motorways: "#1a1a1a", buildings: "#e3dfd5", labels: "#1f1f1f"))
        case .parchment:
            // Warm, old-map tones.
            set(["theme": "faded", "lightPreset": "day"])
            set(colors(land: "#ecdfc4", water: "#a9bfbf", green: "#cdd3a8", roads: "#f7eedb",
                       motorways: "#c9a86a", buildings: "#ddcba6", labels: "#5a4630"))
        case .blueprint:
            // Pale lines on deep blue. Dusk light: night darkens custom colours to near black.
            set(["theme": "monochrome", "lightPreset": "dusk"])
            set(colors(land: "#0f2742", water: "#0a1b30", green: "#123050", roads: "#5d86b5",
                       motorways: "#9cc3ef", buildings: "#16345a", labels: "#cfe3ff"))
        case .moss:
            // Muted greens at dawn.
            set(["theme": "faded", "lightPreset": "dawn"])
            set(colors(land: "#dfe5d6", water: "#9fb8b3", green: "#b9c9a3", roads: "#f3f5ee",
                       motorways: "#a3b08b", buildings: "#d2d8c7", labels: "#3e4a38"))
        case .toyTown:
            // Bright, saturated toy-town colours, tilted and in 3D, with a rounded font.
            set(["theme": "default", "lightPreset": "day", "font": "Rubik"])
            set(colors(land: "#bfe08a", water: "#4cc3e0", green: "#86cf5f", roads: "#fff4dc",
                       motorways: "#ffd479", buildings: "#fff1e0", labels: "#2c4a37"))
        }
        return MapStyle(uri: .standard, configuration: config, reloadPolicy: .always)
    }

    private func colors(land: String, water: String, green: String, roads: String,
                        motorways: String, buildings: String, labels: String) -> [String: String] {
        [
            "colorLand": land, "colorWater": water, "colorGreenspace": green,
            "colorRoads": roads, "colorMotorways": motorways, "colorTrunks": motorways,
            "colorBuildings": buildings, "colorPlaceLabels": labels, "colorRoadLabels": labels,
        ]
    }

    /// The fog drawn over unexplored ground, chosen so cleared areas stand out: a pale haze over
    /// Dusk, blank paper over Ink (unexplored = unmapped), a dark veil over Sepia, Blueprint and Moss,
    /// and white cloud over Toy.
    var fogColor: FogTileRenderer.FogColor {
        switch self {
        case .dusk: .init(red: 0.80, green: 0.83, blue: 0.90, alpha: 0.88)
        case .ink: .init(red: 0.96, green: 0.95, blue: 0.92, alpha: 0.95)
        case .parchment: .init(red: 0.44, green: 0.36, blue: 0.27, alpha: 0.80)
        case .blueprint: .init(red: 0.04, green: 0.10, blue: 0.19, alpha: 0.82)
        case .moss: .init(red: 0.33, green: 0.39, blue: 0.31, alpha: 0.72)
        case .toyTown: .init(red: 0.97, green: 0.98, blue: 1.0, alpha: 0.98)
        }
    }
}
