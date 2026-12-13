import Foundation

/// Compact time units for per-cell storage.
///
/// Days and minutes are counted in UTC from 2000-01-01, starting at 1 so that 0 can mean "never".
/// The 2000 epoch leaves room for imported location history (e.g. Google Takeout goes back to ~2010).
/// `UInt16` days last until the year 2179.
nonisolated enum FogCalendar {
    /// 2000-01-01T00:00:00Z
    static let epoch = Date(timeIntervalSince1970: 946_684_800)
    static let secondsPerDay: Double = 86_400

    /// Day number for `date` (1 = 2000-01-01). Earlier dates clamp to 1.
    static func day(for date: Date) -> UInt16 {
        UInt16(clamping: Int((dayValue(for: date)).rounded(.down)))
    }

    /// Continuous day number, for decay evaluation (1.5 = noon on 2000-01-01).
    static func dayValue(for date: Date) -> Double {
        max(1, date.timeIntervalSince(epoch) / secondsPerDay + 1)
    }

    /// Minute number for `date` (1 = first minute of 2000-01-01). Earlier dates clamp to 1.
    static func minute(for date: Date) -> UInt32 {
        let minutes = (date.timeIntervalSince(epoch) / 60).rounded(.down) + 1
        return UInt32(min(max(minutes, 1), Double(UInt32.max)))
    }

    static func date(forDay day: UInt16) -> Date {
        epoch.addingTimeInterval(Double(Int(day) - 1) * secondsPerDay)
    }
}
