import Foundation

/// Some recorders label their own wall-clock recording times with a literal Z.
/// Keep that convention separate from recorders that return genuine UTC instants.
public enum RecordingClock: Equatable {
    case utc
    case recorderLocal(TimeZone)

    public var displayTimeZone: TimeZone {
        switch self {
        case .utc: return .current
        case .recorderLocal(let zone): return zone
        }
    }

    public var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = displayTimeZone
        return calendar
    }

    public var timeZone: TimeZone {
        switch self {
        case .utc: return TimeZone(secondsFromGMT: 0)!
        case .recorderLocal(let zone): return zone
        }
    }

    private func formatter(_ pattern: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = pattern
        formatter.isLenient = false
        return formatter
    }

    public func searchString(from date: Date) -> String {
        formatter("yyyy-MM-dd'T'HH:mm:ss'Z'").string(from: date)
    }

    public func parseSearchString(_ value: String) -> Date? {
        if case .recorderLocal = self, value.hasSuffix("Z") {
            return formatter("yyyy-MM-dd'T'HH:mm:ss'Z'").date(from: value)
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        return iso.date(from: value)
    }

    public func playbackString(from date: Date) -> String {
        formatter("yyyyMMdd'T'HHmmss'Z'").string(from: date)
    }

    public func parsePlaybackString(_ value: String) -> Date? {
        formatter("yyyyMMdd'T'HHmmss'Z'").date(from: value)
    }

    /// A wall-clock recorder may still be on the Mac's calendar day when UTC has
    /// advanced to the next day. Try that date first, then adjacent UTC dates.
    public static func probeDays(now: Date, localTimeZone: TimeZone = .current) -> [Date] {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = localTimeZone
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let localParts = local.dateComponents([.year, .month, .day], from: now)
        let localDateAsUTC = utc.date(from: localParts) ?? utc.startOfDay(for: now)
        let utcDay = utc.startOfDay(for: now)
        let candidates = [localDateAsUTC, utcDay,
                          utc.date(byAdding: .day, value: -1, to: utcDay)!,
                          utc.date(byAdding: .day, value: 1, to: utcDay)!]
        var days: [Date] = []
        for day in candidates where !days.contains(day) { days.append(day) }
        return days
    }

    /// Returns nil when no current recording identifies the recorder's convention.
    public static func infer(lastEnd: Date, now: Date, queryDay: Date? = nil) -> RecordingClock? {
        if let queryDay {
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(secondsFromGMT: 0)!
            let start = utc.startOfDay(for: queryDay)
            let end = utc.date(byAdding: .day, value: 1, to: start)!
            // The search itself clips a continuous UTC recording at midnight.
            // That clipped endpoint says nothing about the recorder's clock.
            if abs(lastEnd.timeIntervalSince(start)) <= 300 ||
                abs(lastEnd.timeIntervalSince(end)) <= 300 { return nil }
        }
        let difference = lastEnd.timeIntervalSince(now)
        if abs(difference) <= 180 { return .utc }
        let quarterHour = 900.0
        let rounded = (difference / quarterHour).rounded() * quarterHour
        guard abs(difference - rounded) <= 180,
              rounded >= -12 * 3600, rounded <= 14 * 3600,
              rounded != 0,
              let fixedZone = TimeZone(secondsFromGMT: Int(rounded)) else { return nil }
        let zone = TimeZone.current.secondsFromGMT(for: now) == Int(rounded) ? TimeZone.current : fixedZone
        return .recorderLocal(zone)
    }

    public static func resolve(setting: RecordingTimeSetting?, timeZoneID: String?,
                               recentEnd: Date?, now: Date, previous: RecordingClock? = nil) -> RecordingClock {
        switch setting ?? .automatic {
        case .standardUTC: return .utc
        case .recorderLocal:
            guard let timeZoneID, let zone = TimeZone(identifier: timeZoneID) else { return .utc }
            return .recorderLocal(zone)
        case .automatic:
            if let recentEnd, let inferred = infer(lastEnd: recentEnd, now: now) { return inferred }
            return previous ?? .utc
        }
    }
}
