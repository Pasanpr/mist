import Foundation
import Observation
import os

/// The user's home and the evidence used to suggest one (ARCHITECTURE.md §9).
///
/// Fog returns faster near home, so decay depends on it. The user can set it by hand; otherwise
/// recent overnight stays suggest one and the user confirms. Moving keeps the old neighbourhood
/// clear for a long time automatically: it's now far from home.
@Observable
final class HomeStore {
    struct Home: Codable, Equatable {
        var coordinate: GeoPoint
        var since: Date
        /// Suggested by detection (and confirmed) rather than set by hand.
        var detected: Bool
    }

    private(set) var home: Home?
    /// A detected place waiting for the user to confirm or decline.
    private(set) var suggestion: HomeSuggestion?

    @ObservationIgnored private var saved: Saved
    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private let config: MistConfig
    @ObservationIgnored private let log = Logger(subsystem: "mist", category: "HomeStore")

    private struct Saved: Codable {
        var home: Home?
        var previousHomes: [Home] = []
        /// Places the user said weren't home, so they aren't suggested again.
        var declined: [GeoPoint] = []
        var stays = StayLog()
        /// Start of the stationary stretch in progress, kept across app restarts.
        var openStay: Stay?
    }

    init(config: MistConfig = .standard, fileURL: URL? = HomeStore.defaultFileURL()) {
        self.config = config
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(Saved.self, from: data) {
            saved = decoded
        } else {
            saved = Saved()
        }
        home = saved.home
        refreshSuggestion()
    }

    static func defaultFileURL() -> URL? {
        try? FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("home.json")
    }

    // MARK: Setting home

    /// Sets the home. The previous one is kept in history.
    func setHome(_ coordinate: GeoPoint, detected: Bool = false, now: Date = Date()) {
        if let current = saved.home { saved.previousHomes.append(current) }
        saved.home = Home(coordinate: coordinate, since: now, detected: detected)
        home = saved.home
        refreshSuggestion(now: now)
        save()
    }

    func clearHome() {
        saved.home = nil
        home = nil
        refreshSuggestion()
        save()
    }

    /// The user agreed the suggestion is home (or that they moved there).
    func acceptSuggestion() {
        guard let suggestion else { return }
        setHome(suggestion.coordinate, detected: true)
    }

    /// The user said the suggestion isn't home; don't suggest it again.
    func declineSuggestion() {
        guard let suggestion else { return }
        saved.declined.append(suggestion.coordinate)
        refreshSuggestion()
        save()
    }

    // MARK: Evidence

    func record(_ stay: Stay, now: Date = Date()) {
        saved.stays.record(stay)
        saved.stays.prune(before: now.addingTimeInterval(-Double(config.stayRetentionDays) * 86_400))
        refreshSuggestion(now: now)
        save()
    }

    /// The user stopped moving here.
    func beganStationary(at coordinate: GeoPoint, time: Date) {
        saved.openStay = Stay(coordinate: coordinate, start: time, end: time)
        save()
    }

    /// The user is moving again (or the app saw a fix after being stopped), so the stay ends.
    /// If they've clearly left already, how long they stayed is unknown, so it's dropped.
    func endedStationary(at time: Date, location: GeoPoint?) {
        guard let open = saved.openStay else { return }
        saved.openStay = nil
        if let location, location.distance(to: open.coordinate) > config.homeClusterRadiusMeters {
            save()
            return
        }
        record(Stay(coordinate: open.coordinate, start: open.start, end: time), now: time)
    }

    var hasOpenStay: Bool { saved.openStay != nil }

    func refreshSuggestion(now: Date = Date()) {
        let candidate = HomeDetector(config: config).candidate(from: saved.stays.stays, now: now)
        let next = HomeSuggestion.make(candidate: candidate, home: home?.coordinate,
                                       declined: saved.declined, config: config)
        if next != suggestion { suggestion = next }
    }

    func eraseAll() {
        saved = Saved()
        home = nil
        suggestion = nil
        save()
    }

    private func save() {
        guard let fileURL else { return }
        do {
            let data = try JSONEncoder().encode(saved)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            log.error("Saving home failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
