import Foundation

/// Helm's time wording, reproduced from the dashboard's `lib/time.ts` (spec 0.5). The server
/// never sends "3 hours ago": every age is computed here from now.
enum HelmTime {
    private static let minute = 60.0
    private static let hour = 60 * minute
    private static let day = 24 * hour

    private static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// An instant with any offset form helm writes: `Z`, `-05:00`, `+00:00`, with or without fractions.
    static func instant(_ iso: String?) -> Date? {
        guard let iso = iso?.trimmingCharacters(in: .whitespaces), !iso.isEmpty else { return nil }
        return plain.date(from: iso) ?? withFraction.date(from: iso)
    }

    /// How API dates are read and written: Gregorian in the POSIX locale, whatever calendar the
    /// phone shows, in the phone's own time zone. Display keeps the user's calendar.
    static var apiCalendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.locale = Locale(identifier: "en_US_POSIX")
        c.timeZone = .current
        return c
    }

    /// A bare `YYYY-MM-DD` as local midnight.
    static func day(_ s: String?) -> Date? {
        guard let s, let (y, m, d) = parts(s) else { return nil }
        return apiCalendar.date(from: DateComponents(year: y, month: m, day: d))
    }

    private static func parts(_ s: String) -> (Int, Int, Int)? {
        let bits = s.split(separator: "-")
        guard s.count == 10, bits.count == 3, bits[0].count == 4, bits[1].count == 2, bits[2].count == 2,
              let y = Int(bits[0]), let m = Int(bits[1]), let d = Int(bits[2]) else { return nil }
        return (y, m, d)
    }

    /// The local Gregorian date as YYYY-MM-DD, the form the vault writes dates in.
    static func localDate(_ date: Date) -> String {
        let c = apiCalendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static func plural(_ n: Int, _ unit: String) -> String { "\(n) \(unit)\(n == 1 ? "" : "s")" }

    private static func round(_ x: Double) -> Int { Int((x + 0.5).rounded(.down)) }

    private static func span(_ s: Double) -> String {
        if s < hour { return plural(max(1, round(s / minute)), "minute") }
        if s < day { return plural(round(s / hour), "hour") }
        if s < 14 * day { return plural(round(s / day), "day") }
        if s < 60 * day { return plural(round(s / (7 * day)), "week") }
        if s < 730 * day { return plural(round(s / (30 * day)), "month") }
        return plural(round(s / (365 * day)), "year")
    }

    /// "3 hours ago" for a past time, "in 20 minutes" for a future one.
    static func age(_ iso: String?, now: Date = Date()) -> String {
        guard let at = instant(iso) else { return "at an unreadable time" }
        return age(of: at, now: now)
    }

    static func age(of at: Date, now: Date = Date()) -> String {
        let diff = now.timeIntervalSince(at)
        if abs(diff) < minute { return "just now" }
        return diff > 0 ? "\(span(diff)) ago" : "in \(span(-diff))"
    }

    /// "Nov 15", with the year when it is not this year.
    static func shortDate(_ date: String, today: String, locale: Locale = .current) -> String {
        guard let d = day(date) else { return date }
        let f = DateFormatter()
        f.locale = locale
        f.setLocalizedDateFormatFromTemplate(date.prefix(4) == today.prefix(4) ? "MMMd" : "MMMdyyyy")
        return f.string(from: d)
    }

    static func dueLabel(_ date: String, today: String, locale: Locale = .current) -> String {
        if date < today { return "overdue" }
        if date == today { return "due today" }
        return "due \(shortDate(date, today: today, locale: locale))"
    }

    /// "today", "yesterday", "5 days ago" between two calendar dates.
    static func daysAgo(_ date: String, today: String) -> String {
        guard let (y1, m1, d1) = parts(date), let (y2, m2, d2) = parts(today) else { return date }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        guard let from = utc.date(from: DateComponents(year: y1, month: m1, day: d1)),
              let to = utc.date(from: DateComponents(year: y2, month: m2, day: d2)) else { return date }
        let days = round(to.timeIntervalSince(from) / day)
        if days <= 0 { return "today" }
        if days == 1 { return "yesterday" }
        return "\(days) days ago"
    }
}

/// Byte sizes as the Devices tab writes them: binary GB for memory, decimal for disk.
enum ByteText {
    static func gb(_ bytes: Double, base: Double) -> String {
        let n = bytes / (base * base * base)
        let (value, unit) = n >= 1000 ? (n / 1000, "TB") : (n, "GB")
        let shown: String
        if value >= 100 {
            shown = String(format: "%.0f", value)
        } else {
            let one = String(format: "%.1f", value)
            shown = one.hasSuffix(".0") ? String(one.dropLast(2)) : one
        }
        return "\(shown) \(unit)"
    }
}
