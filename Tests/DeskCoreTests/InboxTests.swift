import Foundation
import Testing
@testable import DeskCore

@Test func fourLists() throws {
    let inbox = try Sample.load().inbox
    #expect(inbox.needs_you.map(\.employee) == ["Alex"])
    #expect(inbox.worth_noticing.map(\.ref.kind) == ["work", "notice"])
    #expect(inbox.worth_noticing.last?.timestamp == nil)
    #expect(inbox.worth_noticing.first?.ref.project == "reports")
    #expect(inbox.you_could.map(\.title) == ["Include a summary?"])
    let blocker = try #require(inbox.blockers.first)
    #expect(blocker.on_whom == ["owner"])
    #expect(blocker.waiting_for == "Reporting date")
    #expect(blocker.timestamp != nil)
    #expect(blocker.waitStart == "Unknown")
}

@Test func questionAndReceipt() throws {
    let sample = try Sample.load()
    let row = try #require(sample.inbox.needs_you.first)
    #expect(row.home == "alex")
    #expect(row.ref.id == sample.question.question_id)
    #expect(row.id != sample.question.question_id)
    let data = try sample.question.submission(answer: " Monday ")
    #expect(try JSONDecoder().decode([String: String].self, from: data) == sample.post)
    let receipt = try JSONEncoder().encode(sample.receipt)
    #expect(Reply(status: 200, body: receipt, submitted: data)
            == .received("event-66666666666666666666666666666666"))
    let error = try JSONEncoder().encode(sample.error)
    #expect(Reply(status: 409, body: error, submitted: data) == .refresh)
}
