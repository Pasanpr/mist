import Foundation

/// A period the user stayed in one place, from a system visit or a stretch of being stationary.
nonisolated struct Stay: Codable, Equatable, Sendable {
    var coordinate: GeoPoint
    var start: Date
    var end: Date

    func covers(_ date: Date) -> Bool {
        start <= date && date <= end
    }
}

/// Recent stays, kept just long enough to spot where the user sleeps.
nonisolated struct StayLog: Codable, Equatable, Sendable {
    private(set) var stays: [Stay] = []

    /// Adds a stay. A stay that starts at the same time and place as one already logged replaces it
    /// (a visit is reported once on arrival and again, with its departure, on leaving).
    mutating func record(_ stay: Stay) {
        guard stay.end >= stay.start else { return }
        if let index = stays.firstIndex(where: {
            abs($0.start.timeIntervalSince(stay.start)) < 60 && $0.coordinate.distance(to: stay.coordinate) < 100
        }) {
            stays[index].end = max(stays[index].end, stay.end)
        } else {
            stays.append(stay)
        }
    }

    /// Drops stays that ended before `cutoff`.
    mutating func prune(before cutoff: Date) {
        stays.removeAll { $0.end < cutoff }
    }
}

/// Finds where the user sleeps: the place they were at `homeCheckHour` on most recent nights.
nonisolated struct HomeDetector: Sendable {
    var config: MistConfig = .standard
    var calendar: Calendar = .current

    /// A suggested home, or nil if no place has enough nights yet.
    func candidate(from stays: [Stay], now: Date) -> GeoPoint? {
        let nights = sleepingPlaces(from: stays, now: now)
        guard nights.count >= config.homeNightsRequired else { return nil }
        // The place with the most nearby nights.
        var best: [GeoPoint] = []
        for night in nights {
            let nearby = nights.filter { $0.distance(to: night) <= config.homeClusterRadiusMeters }
            if nearby.count > best.count { best = nearby }
        }
        guard best.count >= config.homeNightsRequired else { return nil }
        let latitude = best.map(\.latitude).reduce(0, +) / Double(best.count)
        let longitude = best.map(\.longitude).reduce(0, +) / Double(best.count)
        return GeoPoint(latitude: latitude, longitude: longitude)
    }

    /// Where the user was at the check hour on each of the recent nights it's known for.
    func sleepingPlaces(from stays: [Stay], now: Date) -> [GeoPoint] {
        guard var check = calendar.date(bySettingHour: config.homeCheckHour, minute: 0, second: 0, of: now) else { return [] }
        if check > now, let previous = calendar.date(byAdding: .day, value: -1, to: check) { check = previous }
        var places: [GeoPoint] = []
        for _ in 0..<config.homeNightsConsidered {
            // The longest stay covering that moment, if any.
            if let stay = stays.filter({ $0.covers(check) })
                .max(by: { $0.end.timeIntervalSince($0.start) < $1.end.timeIntervalSince($1.start) }) {
                places.append(stay.coordinate)
            }
            guard let previous = calendar.date(byAdding: .day, value: -1, to: check) else { break }
            check = previous
        }
        return places
    }
}

/// What to ask the user about a detected home, if anything.
nonisolated enum HomeSuggestion: Equatable, Sendable {
    /// No home is set and the user seems to sleep here.
    case confirm(GeoPoint)
    /// The user seems to sleep somewhere far from their home now.
    case moved(GeoPoint)

    var coordinate: GeoPoint {
        switch self {
        case .confirm(let point), .moved(let point): point
        }
    }

    /// Decides whether a candidate is worth asking about, given the current home and places the
    /// user already said weren't home.
    static func make(candidate: GeoPoint?, home: GeoPoint?, declined: [GeoPoint], config: MistConfig = .standard)
        -> HomeSuggestion? {
        guard let candidate else { return nil }
        let nearDeclined = declined.contains { $0.distance(to: candidate) <= config.homeClusterRadiusMeters * 2 }
        guard !nearDeclined else { return nil }
        guard let home else { return .confirm(candidate) }
        return candidate.distance(to: home) >= config.homeMovedDistanceMeters ? .moved(candidate) : nil
    }
}
