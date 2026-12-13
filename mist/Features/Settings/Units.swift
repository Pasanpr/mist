import Foundation

/// The user's choice of units for distances and speeds.
enum UnitSystem: String, CaseIterable, Identifiable {
    case metric, imperial

    var id: Self { self }

    var name: String {
        switch self {
        case .metric: "Kilometres"
        case .imperial: "Miles"
        }
    }

    static let storageKey = "unitSystem"

    /// Follows the region until the user picks: miles in the US, UK and Liberia.
    static var regionDefault: UnitSystem {
        switch Locale.current.measurementSystem {
        case .us, .uk: .imperial
        default: .metric
        }
    }

    /// A distance in the user's units, e.g. "350 m", "1.2 km", "800 ft", "3.4 mi".
    func format(meters: Double) -> String {
        let measurement: Measurement<UnitLength>
        switch self {
        case .metric:
            measurement = meters < 1_000 ? Measurement(value: meters.rounded(), unit: .meters)
                                         : Measurement(value: meters / 1_000, unit: .kilometers)
        case .imperial:
            let miles = meters / 1_609.344
            measurement = miles < 0.1 ? Measurement(value: (meters * 3.28084).rounded(), unit: .feet)
                                      : Measurement(value: miles, unit: .miles)
        }
        return measurement.formatted(.measurement(width: .abbreviated, usage: .asProvided,
                                                  numberFormatStyle: .number.precision(.fractionLength(0...1))))
    }

    /// A speed in the user's units, e.g. "4.8 km/h" or "3 mph".
    func format(metersPerSecond: Double) -> String {
        let speed = Measurement(value: metersPerSecond, unit: UnitSpeed.metersPerSecond)
            .converted(to: self == .metric ? .kilometersPerHour : .milesPerHour)
        return speed.formatted(.measurement(width: .abbreviated, usage: .asProvided,
                                            numberFormatStyle: .number.precision(.fractionLength(0...1))))
    }
}
