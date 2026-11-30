import Foundation

/// Inclusive calendar-day window for a campaign feed (`start`…`end` in the feed timezone).
///
/// Six for '26 uses this with the feed's own start, end, and timezone
/// (`2026-12-01`…`2026-12-31`, `America/New_York` on the shipped feed).
enum CampaignDayWindow {
    static func normalizeYMD(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 10 else { return nil }
        let prefix = String(trimmed.prefix(10))
        let parts = prefix.split(separator: "-")
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              Int(parts[0]) != nil,
              let month = Int(parts[1]), (1...12).contains(month),
              let day = Int(parts[2]), (1...31).contains(day)
        else { return nil }
        return prefix
    }

    static func ymd(for date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func timeZone(identifier: String, fallbackID: String = "America/New_York") -> TimeZone {
        if let zone = TimeZone(identifier: identifier) { return zone }
        return TimeZone(identifier: fallbackID) ?? .current
    }

    /// Inclusive: `ymd` is inside `start`…`end` after yyyy-MM-dd normalization.
    static func contains(ymd: String, start: String, end: String) -> Bool {
        guard let startKey = normalizeYMD(start),
              let endKey = normalizeYMD(end),
              let dayKey = normalizeYMD(ymd)
        else { return false }
        return dayKey >= startKey && dayKey <= endKey
    }

    static func contains(date: Date, start: String, end: String, timeZone: TimeZone) -> Bool {
        contains(ymd: ymd(for: date, timeZone: timeZone), start: start, end: end)
    }
}
