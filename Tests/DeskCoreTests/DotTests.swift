import Foundation
import Testing
@testable import DeskCore

private func roster(_ marker: String) throws -> [ChatEmployee] {
    try JSONDecoder().decode([ChatEmployee].self, from: Data("""
    [{"id":"one","name":"Ash","route":"configured","latest_reply_id":\(marker)},
     {"id":"two","name":"Ash","route":"configured","latest_reply_id":"fixed"},
     {"id":"legacy","name":"Lee","route":"configured"}]
    """.utf8))
}

@Test func baselineAndScope() throws {
    var dots = ReplyDots()
    dots.refresh(try roster("null"))
    #expect(dots.unread.isEmpty)
    dots.refresh(try roster("\"first\""))
    #expect(dots.unread == ["one"])
    dots.refresh([])
    #expect(dots.unread.isEmpty)
    dots.refresh(try roster("\"second\""))
    #expect(dots.unread.isEmpty)
    dots.refresh(try roster("\"third\""))
    #expect(dots.unread == ["one"])
    dots.refresh(try roster("null"))
    #expect(dots.unread.isEmpty)
}

/// Old replies are already there at the first load after an update. Nothing about them is new.
@Test func oldRepliesHaveNoDot() throws {
    var dots = ReplyDots()
    for _ in 1...2 { // first load, then a refresh
        dots.refresh(try roster("\"old\""))
        #expect(dots.unread.isEmpty)
    }
    dots.viewed("one", reply: "old", active: true, visible: true) // opening the chat
    dots.refresh(try roster("\"old\""))
    #expect(dots.unread.isEmpty)
}

@Test func foregroundExactReply() throws {
    var dots = ReplyDots()
    dots.refresh(try roster("\"old\""))
    dots.refresh(try roster("\"new\""))
    dots.refresh(try roster("\"new\""))
    dots.viewed("two", reply: "new", active: true, visible: true)
    dots.viewed("one", reply: "old", active: true, visible: true)
    dots.viewed("one", reply: "new", active: false, visible: true)
    dots.viewed("one", reply: "new", active: true, visible: false)
    #expect(dots.unread == ["one"])
    dots.viewed("one", reply: "new", active: true, visible: true)
    dots.refresh(try roster("\"new\""))
    #expect(dots.unread.isEmpty)
}

@Test func replyReadBeforeTheListKnowsIt() throws {
    var dots = ReplyDots()
    dots.refresh(try roster("\"old\""))
    dots.viewed("one", reply: "second", earlier: ["old", "first"], active: true, visible: true)
    for marker in ["first", "second"] {
        dots.refresh(try roster("\"\(marker)\""))
        #expect(dots.unread.isEmpty)
    }
    dots.refresh(try roster("\"third\""))
    #expect(dots.unread == ["one"])
    dots.viewed("one", reply: "third", active: false, visible: true)
    dots.refresh(try roster("\"third\""))
    #expect(dots.unread == ["one"])
}

@MainActor @Test func sessionDotIsolation() async throws {
    @MainActor final class State {
        var marker = false
        var code = 200
    }
    let state = State()
    let desk = DeskSession { request in
        let url = request.url!
        let pair = url.path == "/pair"
        let response = HTTPURLResponse(url: url, statusCode: pair ? 303 : state.code, httpVersion: nil,
            headerFields: ["Set-Cookie": "desk=" + String(repeating: "aa", count: 32)])!
        if pair { return (Data(), response) }
        if url.path == "/api/v1/inbox" {
            return (Data(#"{"needs_you":[],"worth_noticing":[],"blockers":[],"you_could":[]}"#.utf8), response)
        }
        if state.marker && url.path.hasSuffix("/employees") {
            return (Data("""
            {"path":"\(url.path)","rows":[{"id":"fern","name":"Fern","route":"configured","latest_reply_id":"b"}]}
            """.utf8), response)
        }
        return (try ChatSample.load().read(url.path), response)
    }
    await desk.openChat("test", port: "9898")
    let old = try #require(desk.destination)
    state.marker = true
    await desk.chatRead(.poll)
    #expect(desk.unread == ["fern"])
    state.code = 401
    await desk.chatRead(.poll)
    #expect(desk.unread.isEmpty)
    state.marker = false
    state.code = 200
    await desk.openChat("test", port: "9898")
    state.marker = true
    await desk.chatRead(.poll)
    desk.viewed("b", at: old, active: true, visible: true)
    #expect(desk.unread == ["fern"])
    let current = try #require(desk.destination)
    desk.viewed("b", at: current, active: true, visible: true)
    #expect(desk.unread.isEmpty)
}
