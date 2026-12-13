import Foundation

/// How deliberately a place was visited. Higher tiers keep fog away longer.
nonisolated enum Tier: UInt8, CaseIterable, Comparable, Sendable {
    /// Car, bus, train.
    case transit = 0
    case cycle = 1
    /// Walking or running.
    case foot = 2
    /// Stopped and spent time there.
    case dwell = 3

    static func < (lhs: Tier, rhs: Tier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// One value per tier, e.g. a duration or radius.
nonisolated struct TierValues<Value: Sendable>: Sendable {
    var transit: Value
    var cycle: Value
    var foot: Value
    var dwell: Value

    subscript(tier: Tier) -> Value {
        get {
            switch tier {
            case .transit: transit
            case .cycle: cycle
            case .foot: foot
            case .dwell: dwell
            }
        }
        set {
            switch tier {
            case .transit: transit = newValue
            case .cycle: cycle = newValue
            case .foot: foot = newValue
            case .dwell: dwell = newValue
            }
        }
    }
}

/// Confidence that movement was real (see ARCHITECTURE.md §10). Stored as a raw byte per cell.
nonisolated enum Trust {
    static let untrusted: UInt8 = 0
    static let low: UInt8 = 100
    static let full: UInt8 = 255
}
