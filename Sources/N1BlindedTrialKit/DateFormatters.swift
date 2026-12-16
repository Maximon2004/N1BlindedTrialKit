import Foundation

/// Minimal locale-independent date formatting utilities used for day-level joins and ISO-8601 export.
public enum DateFormatters {
    /// Formats a `Date` as a local calendar day key (`yyyy-MM-dd`) using the POSIX locale.
    public static func dateKey(from date: Date, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// Parses a `yyyy-MM-dd` day key into a `Date` at start of day in the given calendar.
    public static func date(from dateKey: String, calendar: Calendar = .current) -> Date? {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: dateKey)
    }

    /// Formats a `Date` as an RFC-3339 / ISO-8601 UTC timestamp (`yyyy-MM-dd'T'HH:mm:ssZ`).
    public static func isoUTC(from date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }
}
