import Foundation

/// Making a formatter or reading a date takes longer than using it, and every row does both each time
/// the chat is drawn. These classes are safe to share between threads, and NSCache drops old entries itself.
private enum ClockCache {
    nonisolated(unsafe) static let formatters = NSCache<NSString, DateFormatter>()
    nonisolated(unsafe) static let dates = {
        let cache = NSCache<NSString, NSDate>()
        cache.countLimit = 2000
        return cache
    }()
}

/// When a message was written, in the reader's own time zone and language.
public struct MessageClock {
    private let calendar: Calendar
    private let locale: Locale

    public init(calendar: Calendar = .current, locale: Locale = .current) {
        self.calendar = calendar
        self.locale = locale
    }

    static func date(_ raw: String) -> Date? {
        if let known = ClockCache.dates.object(forKey: raw as NSString) { return known as Date }
        let parser = ISO8601DateFormatter()
        if raw.contains(".") { parser.formatOptions.insert(.withFractionalSeconds) }
        guard let date = parser.date(from: raw) else { return nil }
        ClockCache.dates.setObject(date as NSDate, forKey: raw as NSString)
        return date
    }

    /// Whether a message follows the one before closely enough to share its name and time.
    public func continues(_ raw: String, after previous: String?) -> Bool {
        guard let date = Self.date(raw), let before = previous.flatMap(Self.date) else { return false }
        return calendar.isDate(before, inSameDayAs: date) && (0..<600).contains(date.timeIntervalSince(before))
    }

    /// The time alone today, with the date before that.
    public func asked(_ raw: String, now: Date = .now) -> String? {
        Self.date(raw).map { format($0, calendar.isDate($0, inSameDayAs: now) ? "jmm" : "MMMdjmm") }
    }

    /// For a message still on this Mac.
    public func time(_ date: Date) -> String { format(date, "jmm") }

    /// "8:29 PM". Nil when the time can't be read: show none rather than raw text.
    public func time(_ raw: String) -> String? {
        Self.date(raw).map { format($0, "jmm") }
    }

    /// The full date and time, for a tooltip.
    public func full(_ raw: String) -> String? {
        Self.date(raw).map { format($0, "yMMMMEEEEdjmm") }
    }

    /// The separator above a message, or nil when it was written on the same day as the one before.
    public func day(_ raw: String, after previous: String?, now: Date = .now) -> String? {
        guard let date = Self.date(raw) else { return nil }
        if let before = previous.flatMap(Self.date), calendar.isDate(before, inSameDayAs: date) { return nil }
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
        let thisYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return format(date, thisYear ? "MMMMEEEEd" : "yMMMMEEEEd")
    }

    private func format(_ date: Date, _ template: String) -> String {
        let key = "\(calendar.identifier) \(calendar.timeZone.identifier) \(locale.identifier) \(template)" as NSString
        if let known = ClockCache.formatters.object(forKey: key) { return known.string(from: date) }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.setLocalizedDateFormatFromTemplate(template)
        ClockCache.formatters.setObject(formatter, forKey: key)
        return formatter.string(from: date)
    }
}
