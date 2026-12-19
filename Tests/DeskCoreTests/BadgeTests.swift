import Foundation
import Testing
@testable import DeskCore

@MainActor @Test func quietRepliesOnlyOnArrival() async throws {
    let sample = try ChatSample.load()
    let initial = try await Conversations.load(.start, from: nil) { try sample.read($0) }
    let fresh = try await Conversations.load(.poll, from: initial) { path in
        let data = try sample.read(path)
        guard path.hasSuffix("/timeline") else { return data }
        var page = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        var rows = page["rows"] as! [[String: Any]]
        for (id, direction, kind) in [("fresh","employee","message"),("d","human","message"),("e","employee","question")] {
            var row = rows[0]
            row["id"] = id
            row["direction"] = direction
            row["kind"] = kind
            rows.insert(row, at: 0)
        }
        page["rows"] = rows
        return try JSONSerialization.data(withJSONObject: page)
    }
    #expect(fresh.replyBadges == ["fresh"])
    let reopened = try await Conversations.load(.employee("fern"), from: fresh) { try sample.read($0) }
    #expect(reopened.replyBadges.isEmpty)
}
