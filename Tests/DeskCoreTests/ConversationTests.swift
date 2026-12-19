import Testing
@testable import DeskCore

@Test func conversationLanding() throws {
    var chat = try Conversations(sample: ChatSample.load())
    #expect(chat.section == .chat)
    #expect(chat.employee?.id == "fern")
    #expect(chat.timeline.map(\.id) == ["b"])
    try chat.moreHistory()
    chat.section = .admin
    chat.section = .chat
    #expect(chat.timeline.map(\.id) == ["c", "a", "b"])
    #expect(chat.timeline.map(\.channel) == ["Email", "Slack", "Desk"])
}

@Test func conversationIsolation() throws {
    var chat = try Conversations(sample: ChatSample.load())
    #expect(throws: ChatError.self) { try chat.selectEmployee("other") }
    try chat.selectEmployee("ash")
    #expect(chat.employee?.id == "ash")
    #expect(chat.timeline.isEmpty)
    #expect(chat.history?.path == "/api/v1/chat/ash/timeline")
}
