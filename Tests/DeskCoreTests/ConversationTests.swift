import Testing
@testable import DeskCore

@Test func conversationLanding() throws {
    var chat = try Conversations(sample: ChatSample.load())
    #expect(chat.section == .chat)
    #expect(chat.employee?.id == "fern")
    #expect(chat.thread?.id == "slack7")
    #expect(chat.timeline.map(\.id) == ["b"])
    try chat.moreHistory()
    chat.section = .admin
    chat.section = .chat
    #expect(chat.timeline.map(\.id) == ["a", "b"])
    try chat.moreThreads()
    try chat.selectThread("mail7")
    #expect(chat.timeline.map(\.id) == ["c"])
    try chat.selectThread(nil)
    #expect(chat.thread == nil)
    #expect(chat.timeline.isEmpty)
}

@Test func conversationIsolation() throws {
    var chat = try Conversations(sample: ChatSample.load())
    #expect(throws: ChatError.self) { try chat.selectEmployee("other") }
    #expect(throws: ChatError.self) { try chat.selectThread("mail7") }
    try chat.selectEmployee("ash")
    #expect(chat.employee?.id == "ash")
    #expect(chat.threads?.rows.isEmpty == true)
    #expect(chat.thread == nil)
    #expect(chat.timeline.isEmpty)
    #expect(throws: ChatError.self) { try chat.selectThread("slack7") }
}
