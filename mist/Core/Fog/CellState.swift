import Foundation

/// Everything Mist remembers about one cell.
///
/// Expiry is deliberately *not* stored: it depends on the current home, so `DecayModel`
/// computes it at read time from the last visit day of each tier.
nonisolated struct CellState: Hashable, Sendable {
    /// First day this cell was ever revealed (`FogCalendar` day, 0 = never).
    var firstVisitDay: UInt16 = 0
    /// Most recent visit day per tier, indexed by `Tier.rawValue` (0 = never).
    var lastVisitDay: SIMD4<UInt16> = .zero
    /// Most recent time this cell was touched, for visit debouncing (`FogCalendar` minute).
    var lastSeenMinute: UInt32 = 0
    /// Number of distinct visits (touches separated by at least the debounce interval).
    var visitCount: UInt16 = 0
    /// Lowest trust of any movement that touched this cell.
    var trust: UInt8 = Trust.full

    func lastVisitDay(for tier: Tier) -> UInt16 {
        lastVisitDay[Int(tier.rawValue)]
    }

    var hasBeenVisited: Bool {
        visitCount > 0
    }

    /// Records that movement of `tier` touched this cell at `date`.
    ///
    /// A touch counts as a new visit only if the cell hadn't been touched for `debounce` seconds.
    /// Touches older than the latest one (e.g. imported history) update days but never add visits.
    mutating func recordVisit(tier: Tier, at date: Date, trust: UInt8, debounce: TimeInterval) {
        let day = FogCalendar.day(for: date)
        let minute = FogCalendar.minute(for: date)
        let index = Int(tier.rawValue)

        lastVisitDay[index] = max(lastVisitDay[index], day)
        firstVisitDay = firstVisitDay == 0 ? day : min(firstVisitDay, day)

        let debounceMinutes = UInt32(min(max(debounce / 60, 0), Double(UInt32.max)))
        if visitCount == 0 || (minute > lastSeenMinute && minute - lastSeenMinute >= debounceMinutes) {
            visitCount = visitCount == .max ? .max : visitCount + 1
        }
        lastSeenMinute = max(lastSeenMinute, minute)
        self.trust = min(self.trust, trust)
    }
}
