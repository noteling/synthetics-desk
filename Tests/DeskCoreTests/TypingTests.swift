import Foundation
import Testing
@testable import DeskCore

@MainActor @Test func typingFollowsRosterPoll() async throws {
    let sample = try ChatSample.load()
    let start = try await opened(sample)
    let now = Date(timeIntervalSince1970: 0)
    #expect(start.employee?.typing(at: now) == nil)
    var busy = start
    try busy.replace(people: try await start.refreshedPeople { path in
        guard path.hasSuffix("employees") else { return try sample.read(path) }
        return Data("""
        {"path":"\(path)","rows":[
          {"id":"ash","name":"Ash","route":"configured","processing":{"state":"queued","started_at":null,"message_id":"x"}},
          {"id":"fern","name":"Fern","route":"unavailable","processing":{"state":"running","started_at":"1970-01-01T00:00:00.000000Z","message_id":"y"}}
        ]}
        """.utf8)
    })
    #expect(busy.employees.rows.first?.typing(at: now) == "Waiting for Ash")
    #expect(busy.employee?.typing(at: now + 59) == "Fern is typing…")
    #expect(busy.employee?.typing(at: now + 60) == "Fern is typing… · working for 1m")
    #expect(busy.employee?.typing(at: now + 175) == "Fern is typing… · working for 2m")
    var idle = busy
    try idle.replace(people: try await busy.refreshedPeople { try sample.read($0) })
    #expect(idle.employee?.typing(at: now) == nil)
    #expect(idle.employees.rows.allSatisfy { $0.typing(at: now) == nil })
}
