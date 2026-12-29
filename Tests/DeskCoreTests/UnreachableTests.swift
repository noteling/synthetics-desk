import Foundation
import Testing
@testable import DeskCore

/// Rows as the service sends them (docs/answer-desk.md, `employees`).
private func people(_ reply: String?, name: String = "Ash") throws -> [ChatEmployee] {
    let row = reply.map { #""route":"configured","processing":null,"latest_reply_id":"\#($0)""# }
        ?? #""route":"unavailable","processing":null,"latest_reply_id":null,"unavailable":true"#
    return try JSONDecoder().decode([ChatEmployee].self, from: Data("""
    [{"id":"one","name":"\(name)",\(row)},
     {"id":"two","name":"Lee","route":"configured","processing":null,"latest_reply_id":"fixed"}]
    """.utf8))
}

@Test func anOldReplyIsNotNewWhenSomeoneIsBack() throws {
    var dots = ReplyDots()
    for reply in ["old", nil, nil, "old"] {
        dots.refresh(try people(reply))
        #expect(dots.unread.isEmpty)
    }
    dots.refresh(try people(nil))
    dots.refresh(try people("new")) // written while they couldn't be read
    #expect(dots.unread == ["one"])
}

@Test func aDotStaysWhileSomeoneCannotBeRead() throws {
    var dots = ReplyDots()
    for reply in ["old", "new", nil] { dots.refresh(try people(reply)) }
    #expect(dots.unread == ["one"])
    dots.viewed("one", reply: "new", active: true, visible: true)
    #expect(dots.unread.isEmpty)
    dots.refresh(try people(nil))
    dots.refresh(try people("new"))
    #expect(dots.unread.isEmpty)
}

@Test func someoneFirstSeenWhileUnreadableHasNoBaselineYet() throws {
    var dots = ReplyDots()
    for reply in [nil, nil, "old"] {
        dots.refresh(try people(reply))
        #expect(dots.unread.isEmpty)
    }
    dots.refresh(try people("new"))
    #expect(dots.unread == ["one"])
}

@Test func thePeopleListSaysWhoCannotBeReached() throws {
    func details(_ rows: [ChatEmployee]) -> [String?] {
        EmployeeDirectory(rows, query: "", more: false, unread: []).rows.map(\.detail)
    }
    #expect(details(try people(nil)) == ["Can’t be reached", nil])
    #expect(details(try people(nil, name: "Lee")) == ["Can’t be reached · one", "two"])
    #expect(details(try people("old")) == [nil, nil])
}

/// Their row in the team list can still say all is well. "Free" beside "Can’t be reached" would be wrong; "Off" is not.
@Test func noStatusIsGuessedForSomeoneUnreadable() throws {
    for (health, expected) in [("up", "Status unavailable"), ("down", "Off · Not running")] {
        let inbox = try JSONDecoder().decode(Inbox.self, from: Data("""
        {"needs_you":[],"worth_noticing":[],"blockers":[],"you_could":[],"questions_incomplete":false,
         "team":[{"employee_id":"one","employee":"Ash","state":"waiting","health":"\(health)",
         "questions_state":"ok","needs_count":0}]}
        """.utf8)).validated()
        #expect(SidebarLights(inbox).light(for: try people(nil)[0], at: .now).label == expected)
    }
}
