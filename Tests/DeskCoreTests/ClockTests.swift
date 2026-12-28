import Foundation
import Testing
@testable import DeskCore

private func messageClock(_ zone: String = "America/Los_Angeles") -> MessageClock {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: zone)!
    return MessageClock(calendar: calendar, locale: Locale(identifier: "en_US"))
}

// Newer systems put a narrow no-break space before AM and PM.
private func plain(_ text: String?) -> String? {
    text?.replacingOccurrences(of: "\u{202F}", with: " ")
}

@Test func messageTimeIsLocalAndShort() {
    #expect(plain(messageClock().time("2026-12-28T01:29:43.972281Z")) == "5:29 PM")
    #expect(plain(messageClock("America/New_York").time("2026-12-28T01:29:43Z")) == "8:29 PM")
    #expect(messageClock().time("not a time") == nil)
    #expect(plain(messageClock().full("2026-12-28T01:29:43Z"))?.contains("December 27, 2026") == true)
}

@Test func daySeparatorsFollowTheLocalDay() throws {
    let clock = messageClock()
    let now = try #require(MessageClock.date("2026-12-28T20:00:00Z")) // Noon on Monday the 28th.
    // Two UTC days, one local day: 5:29 PM and 3:59 PM on the 27th.
    #expect(clock.day("2026-12-28T01:29:43Z", after: "2026-12-27T23:59:00Z", now: now) == nil)
    // One UTC day, two local days: 11:59 PM on the 27th, then 12:01 AM on the 28th.
    #expect(clock.day("2026-12-28T08:01:00Z", after: "2026-12-28T07:59:00Z", now: now) == "Today")
    #expect(clock.day("2026-12-28T01:29:43Z", after: nil, now: now) == "Yesterday")
    #expect(clock.day("2026-12-25T20:00:00Z", after: nil, now: now) == "Friday, December 25")
    #expect(clock.day("2025-12-25T20:00:00Z", after: nil, now: now) == "Thursday, December 25, 2025")
    #expect(clock.day("not a time", after: nil, now: now) == nil)
    #expect(clock.day("2026-12-28T20:00:00Z", after: "not a time", now: now) == "Today")
}
