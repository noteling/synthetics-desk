import Foundation
import Testing
@testable import DeskCore

@Test func statusInPlainWords() {
    for (state, reason, words) in [
        (EmployeeLight.State.free, "Idle", "Free"),
        (.free, "Idle · Questions not shared", "Free"),
        (.busy, "Working for 3m", "Working for 3m"),
        (.busy, "Queued", "Hasn’t started on your message yet"),
        (.off, "Worker down", "Off · Not running"),
        (.off, "Retired", "Off · Retired"),
        (.impaired, "Daily limit reached", "Partly off · Daily limit reached"),
        (.needs, "Waiting on your answer", "Needs you")
    ] {
        let light = EmployeeLight(state, reason)
        #expect(light.words == words)
        #expect(light.aged("2 min ago").words == words + " · 2 min ago")
        #expect(light.aged("2 min ago").label == light.label + " · 2 min ago")
    }
}

@Test func messagesCloseTogetherShareAName() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    let clock = MessageClock(calendar: calendar, locale: Locale(identifier: "en_US"))
    #expect(clock.continues("2026-12-28T20:09:59Z", after: "2026-12-28T20:00:00Z"))
    #expect(!clock.continues("2026-12-28T20:10:00Z", after: "2026-12-28T20:00:00Z"))
    #expect(!clock.continues("2026-12-28T08:01:00Z", after: "2026-12-28T07:59:00Z")) // across midnight
    #expect(!clock.continues("2026-12-28T20:00:00Z", after: "2026-12-28T20:00:01Z"))
    #expect(!clock.continues("2026-12-28T20:00:00Z", after: nil))
    #expect(!clock.continues("not a time", after: "2026-12-28T20:00:00Z"))
}

private func request(_ title: String, _ body: String) throws -> Item {
    func text(_ value: String) throws -> String { String(decoding: try JSONEncoder().encode(value), as: UTF8.self) }
    return try JSONDecoder().decode(Item.self, from: Data("""
    {"id":"r","employee":"Ash","home":"h","title":\(text(title)),"body":\(text(body)),"ref":{"kind":"question","id":"q"}}
    """.utf8))
}

@Test func aRequestIsNotSaidTwice() throws {
    #expect(try request("Renew it", "Codex · Synthetics\n\n[do] Renew it\n\nIt costs $14.").details == "It costs $14.")
    #expect(try request("Renew it", "Renew it").details == nil)
    // A shortened title must not hide the rest of its own line.
    #expect(try request("Renew the…", "Renew the domain today\nThanks").details == "Renew the domain today\nThanks")
    // A title that can't be found hides nothing.
    #expect(try request("Other", "Renew it\nNow").details == "Renew it\nNow")
}

@Test func aFailedSendSaysWhatHappenedAndWhatHeCanDo() {
    var sent = ChatSubmission(employee: "ash", thread: nil, text: "x")
    #expect(sent.problem == nil && !sent.canRetry)
    for (state, retry) in [(ChatSubmission.State.notSent, true), (.unconfirmed, true), (.held, true),
                           (.rejected(403), false), (.rejected(413), false)] {
        sent.state = state
        #expect(sent.problem != nil && sent.canRetry == retry)
    }
    sent.uploadRefusal = "This file is too large; choose a file of 10 MiB or less."
    #expect(sent.problem == "Not sent. This file is too large; choose a file of 10 MiB or less.")
}
