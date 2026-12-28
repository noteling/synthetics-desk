import Foundation

/// When a message was written, in the reader's own time zone and language.
public struct MessageClock {
    private let calendar: Calendar
    private let locale: Locale

    public init(calendar: Calendar = .current, locale: Locale = .current) {
        self.calendar = calendar
        self.locale = locale
    }

    static func date(_ raw: String) -> Date? {
        let parser = ISO8601DateFormatter()
        if raw.contains(".") { parser.formatOptions.insert(.withFractionalSeconds) }
        return parser.date(from: raw)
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
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }
}
