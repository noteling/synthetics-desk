import Foundation
import Testing
@testable import DeskCore

@MainActor @Test func typingFollowsRosterPoll() async throws {
    let sample = try ChatSample.load()
    let start = try await Conversations.load(.start, from: nil) { try sample.read($0) }
    let now = Date(timeIntervalSince1970: 0)
    #expect(start.employee?.typing(at: now) == nil)
    let busy = try await Conversations.load(.poll, from: start) { path in
        guard path.hasSuffix("employees") else { return try sample.read(path) }
        return Data("""
        {"path":"\(path)","rows":[
          {"id":"ash","name":"Ash","route":"configured","processing":{"state":"queued","started_at":null,"message_id":"x"}},
          {"id":"fern","name":"Fern","route":"unavailable","processing":{"state":"running","started_at":"1970-01-01T00:00:00.000000Z","message_id":"y"}}
        ]}
        """.utf8)
    }
    #expect(busy.employees.rows.first?.typing(at: now) == "Ash is typing…")
    #expect(busy.employee?.typing(at: now + 59) == "Fern is typing…")
    #expect(busy.employee?.typing(at: now + 60) == "Fern is typing… · working for 1m")
    #expect(busy.employee?.typing(at: now + 175) == "Fern is typing… · working for 2m")
    let idle = try await Conversations.load(.poll, from: busy) { try sample.read($0) }
    #expect(idle.employee?.typing(at: now) == nil)
    #expect(idle.employees.rows.allSatisfy { $0.typing(at: now) == nil })
}
