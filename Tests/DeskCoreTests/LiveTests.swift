import Foundation
import Testing
@testable import DeskCore

@MainActor private final class Backend {
    let cookie = "desk=" + String(repeating: "aa", count: 32)
    var status = 200
    var postStatus = 200
    var duringSend: (() async -> Void)?
    var posts = [[String: Any]]()
    var change = false
    var interrupt: (() async -> Void)?
    var paths = [String]()
    lazy var desk: DeskSession = DeskSession { [unowned self] in try await self.handle($0) }
    func handle(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let mismatch = status == -1
        func reply(_ code: Int, _ data: Data) -> (Data, HTTPURLResponse) {
            (data, HTTPURLResponse(url: mismatch ? URL(string: "https://invalid.example")! : url,
                statusCode: code, httpVersion: nil, headerFields: ["Set-Cookie": self.cookie])!)
        }
        switch url.path {
        case "/api/v1/chat/fern/send":
            if request.httpMethod == "POST" {
                posts.append(try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any])
                if let action = duringSend { duringSend = nil; await action() }
            }
            return reply(request.httpMethod == "GET" ? 200 : postStatus, Data((request.httpMethod == "GET"
                ? #"{"nonce":"n","token":"t"}"#
                : #"{"thread":"slack7","id":"a","receipt":"accepted"}"#).utf8))
        case "/pair": return reply(303, Data())
        case "/api/v1/inbox": return reply(200, Data(#"{"needs_you":[],"worth_noticing":[],"blockers":[],"you_could":[]}"#.utf8))
        default:
            #expect(url.host == "127.0.0.1" && url.port == 9898)
            #expect(request.value(forHTTPHeaderField: "Cookie") == cookie)
            #expect(request.httpMethod == "GET")
            paths.append(url.path + (url.query.map { "?" + $0 } ?? ""))
            let page = try ChatSample.load().read(paths.last!)
            let code = status
            if let action = interrupt { interrupt = nil; await action() }
            if change {
                return reply(200, Data(String(decoding: page, as: UTF8.self)
                    .replacingOccurrences(of: "Thursday", with: "Friday").utf8))
            }
            return reply(code == -1 ? 200 : code, page)
        }
    }
}

@MainActor @Test func livePages() async throws {
    let server = Backend(), desk = server.desk
    await desk.chatRead(.start)
    #expect(server.paths.isEmpty)
    await desk.pair("test", port: "9898")
    await desk.chatRead(.start)
    #expect(desk.chat?.thread?.id == "slack7")
    await desk.chatRead(.moreHistory)
    await desk.chatRead(.moreThreads)
    server.paths.removeAll()
    await desk.chatRead(.poll)
    #expect(server.paths == ["/api/v1/chat/fern/threads","/api/v1/chat/fern/threads/slack7"])
    #expect(desk.chat?.timeline.map(\.id) == ["a","b"])
    server.change = true
    await desk.chatRead(.poll)
    #expect(desk.chat?.timeline.map(\.text) == ["Which day?", "Would Friday work?"])
    #expect(desk.chat?.history?.older == nil)
    await desk.chatRead(.thread("mail7"))
    #expect(desk.chat?.timeline.first?.id == "c")
    await desk.chatRead(.thread(nil))
    #expect(desk.chat?.history == nil)
    await desk.chatRead(.poll)
    #expect(desk.chat?.thread == nil)
    await desk.chatRead(.employee("ash"))
    #expect(desk.chat?.threads?.rows.isEmpty == true)
    #expect(desk.chat?.history == nil)
    desk.disconnect()
    #expect(desk.chat == nil)
}

@MainActor @Test func liveFailures() async {
    let server = Backend(), desk = server.desk
    await desk.pair("test", port: "9898")
    for code in [-1, 403, 404, 409, 503, 401] {
        server.status = 200
        await desk.chatRead(.start)
        #expect(desk.chat != nil && desk.chatError == nil)
        server.status = code
        await desk.chatRead(.poll)
        #expect((desk.chat != nil) == (code == 503))
        #expect(desk.paired == (code != 401))
        if code == 401 { #expect(desk.inbox == nil) }
        else { #expect(desk.chatError == (code == -1 ? .invalid : ChatError(status: code))) }
    }
}

@MainActor @Test func liveRace() async {
    let server = Backend(), desk = server.desk
    await desk.pair("test", port: "9898")
    await desk.chatRead(.start)
    server.interrupt = { await desk.chatRead(.employee("ash")) }
    await desk.chatRead(.poll)
    #expect(desk.chat?.employee?.id == "ash")
    #expect(desk.chat?.history == nil)
    for code in [200,401] {
        server.status = code
        server.interrupt = {
            desk.disconnect()
            server.status = 200
            await desk.pair("again", port: "9898")
        }
        await desk.chatRead(.start)
        #expect(desk.paired && desk.chat == nil && desk.chatError == nil)
    }
}

@MainActor @Test func livePriority() async {
    let server = Backend(), desk = server.desk
    await desk.pair("test", port: "9898")
    await desk.chatRead(.start)
    server.interrupt = { await desk.chatRead(.poll) }
    await desk.chatRead(.employee("ash"))
    #expect(desk.chat?.employee?.id == "ash")
    server.interrupt = { await desk.refresh() }
    await desk.chatRead(.employee("fern"))
    #expect(desk.chat?.employee?.id == "ash")
    let count = server.paths.count
    await desk.chatRead(.employee("../"))
    #expect(server.paths.count == count && desk.chatError == .invalid)
    await desk.chatRead(.start)
    await desk.chatRead(.thread("../"))
    #expect(server.paths.count == count + 3 && desk.chatError == .invalid)
}

@MainActor @Test func liveDisconnectDuringRead() async {
    let server = Backend(), desk = server.desk
    await desk.pair("test", port: "9898")
    server.interrupt = { desk.disconnect() }
    await desk.chatRead(.start)
    #expect(!desk.paired && desk.chat == nil && desk.chatError == nil)
    #expect(server.paths.count == 1)
}

@MainActor @Test func composeTargets() async throws {
    let server = Backend(), desk = server.desk
    await desk.pair("test", port: "9898")
    await desk.chatRead(.start)
    let first = try #require(desk.destination)
    desk.edit("thread", at: first)
    await desk.chatRead(.thread(nil))
    let new = try #require(desk.destination)
    #expect(desk.draft(at: new).isEmpty)
    desk.edit("new", at: new)
    await desk.chatRead(.employee("ash"))
    let ash = try #require(desk.destination)
    #expect(desk.draft(at: ash).isEmpty)
    await desk.compose(first)
    #expect(desk.outgoing == nil)
    #expect(desk.draft(at: first) == "thread")
    #expect(desk.draft(at: new) == "new")
    server.status = 401
    await desk.chatRead(.poll)
    #expect(desk.draft(at: first).isEmpty)
    server.status = 200
    await desk.pair("test", port: "9898")
    await desk.chatRead(.start)
    desk.edit("stale", at: first)
    #expect(desk.destination != first)
    #expect(desk.draft(at: first).isEmpty)
}

@MainActor @Test func composeRefresh() async throws {
    let server = Backend(), desk = server.desk
    await desk.pair("test", port: "9898")
    await desk.chatRead(.start)
    await desk.chatRead(.thread(nil))
    let new = try #require(desk.destination)
    desk.edit("   ", at: new)
    await desk.compose(new)
    #expect(desk.draft(at: new) == "   ")
    desk.edit("Which day?", at: new)
    server.paths.removeAll()
    await desk.compose(new)
    #expect(desk.draft(at: new).isEmpty)
    #expect(server.paths == ["/api/v1/chat/fern/threads","/api/v1/chat/fern/threads/slack7"])
    #expect(desk.outgoing == nil)
    await desk.chatRead(.moreThreads)
    await desk.chatRead(.thread("mail7"))
    #expect(desk.outgoing == nil)
    await desk.chatRead(.thread("slack7"))
    await desk.chatRead(.moreHistory)
    #expect(desk.outgoing == nil)
}

@Test func composeMatch() throws {
    var sent = ChatSubmission(employee: "fern", thread: "slack7", text: "Which day?")
    let sample = try ChatSample.load()
    var page = try sample.history("fern", "slack7")
    try page.more(using: sample.read)
    let row = page.rows[1]
    sent.state = .accepted(thread: "slack7", id: "a")
    #expect(sent.matches(row, employee: "fern", thread: "slack7"))
    #expect(!sent.matches(row, employee: "ash", thread: "slack7"))
    #expect(!sent.matches(row, employee: "fern", thread: "mail7"))
    sent.state = .accepted(thread: "slack7", id: "b")
    #expect(!sent.matches(row, employee: "fern", thread: "slack7"))
    #expect(!sent.matches(page.rows[0], employee: "fern", thread: "slack7"))
    sent.state = .unconfirmed
    #expect(!sent.matches(row, employee: "fern", thread: "slack7"))
    let echo = ChatMessage(id: "z", time: "", text: sent.text, channel: "Desk",
                           direction: .human, kind: .message, receipt: .accepted,
                           parent: nil, request_id: sent.id)
    #expect(sent.matches(echo, employee: "fern", thread: "slack7"))
    #expect(!sent.matches(echo, employee: "fern", thread: "mail7"))
}

@MainActor @Test func composeWhilePending() async throws {
    let server = Backend(), desk = server.desk
    await desk.pair("test", port: "9898")
    await desk.chatRead(.start)
    await desk.chatRead(.thread(nil))
    let target = try #require(desk.destination)
    desk.edit("first", at: target)
    server.duringSend = { desk.edit("next", at: target) }
    await desk.compose(target)
    server.duringSend = nil
    let current = try #require(desk.destination)
    #expect(desk.draft(at: current) == "next")
    #expect(desk.draft(at: target).isEmpty)
    desk.edit("second", at: current)
    await desk.compose(current)
    #expect(server.posts.last?["text"] as? String == "second")
    #expect(server.posts.last?["thread"] as? String == "slack7")
    #expect(desk.outgoing == nil)
}

@MainActor @Test func composeUnconfirmed() async throws {
    let server = Backend(), desk = server.desk
    await desk.pair("test", port: "9898")
    await desk.chatRead(.start)
    let target = try #require(desk.destination)
    server.postStatus = 503
    desk.edit("lost receipt", at: target)
    await desk.compose(target)
    let sent = try #require(desk.outgoing)
    #expect(sent.state == .unconfirmed)
    desk.edit("do not overwrite", at: target)
    await desk.compose(target)
    #expect(desk.outgoing?.id == sent.id)
    #expect(desk.draft(at: target) == "do not overwrite")
    server.postStatus = 200
    server.paths.removeAll()
    await desk.retrySubmission(UUID())
    #expect(desk.outgoing?.state == .unconfirmed)
    await desk.retrySubmission(sent.id)
    #expect(server.paths == ["/api/v1/chat/fern/threads","/api/v1/chat/fern/threads/slack7"])
    #expect(server.posts.last?["request_id"] as? String == sent.id.uuidString)
    #expect(desk.outgoing == nil)
}

@MainActor @Test func pollRecovery() async {
    let server = Backend(), desk = server.desk
    await desk.pair("test", port: "9898")
    await desk.chatRead(.start)
    await desk.chatRead(.moreHistory)
    server.status = 503
    await desk.chatRead(.poll)
    #expect(desk.chat?.timeline.map(\.id) == ["a","b"])
    #expect(desk.chatError == .unavailable)
    server.status = 200
    await desk.chatRead(.poll)
    #expect(desk.chatError == nil)
    server.status = 503
    await desk.chatRead(.employee("ash"))
    #expect(desk.chat == nil)
}

@MainActor @Test func pollPromotion() async throws {
    let sample = try ChatSample.load()
    let start = try await Conversations.load(.start, from: nil) { try sample.read($0) }
    let next = try await Conversations.load(.poll, from: start) { path in
        let data = try sample.read(path)
        if path.hasSuffix("/threads") {
            var json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            var rows = json["rows"] as! [[String: Any]]
            rows.insert(rows[0], at: 0)
            rows[0]["id"] = "mail7"
            rows[0]["title"] = "Promoted"
            json["rows"] = rows
            json["older"] = "rotated"
            return try JSONSerialization.data(withJSONObject: json)
        }
        return data
    }
    #expect(next.threads?.rows.map(\.id) == ["mail7","slack7"])
    #expect(next.threads?.older == "t1")
    let more = try await Conversations.load(.moreThreads, from: next) { try sample.read($0) }
    #expect(more.threads?.rows.map(\.title) == ["Promoted","Planning"])
    #expect(more.threads?.older == nil)
}

@MainActor @Test func pollBridge() async throws {
    let sample = try ChatSample.load()
    let start = try await Conversations.load(.start, from: nil) { try sample.read($0) }
    let next = try await Conversations.load(.poll, from: start) { path in
        if path.hasSuffix("/slack7") || path.hasSuffix("?older=bridge") {
            let data = try sample.read("/api/v1/chat/fern/threads/slack7")
            var json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            var rows = json["rows"] as! [[String: Any]]
            if path.hasSuffix("/slack7") {
                rows[0]["id"] = "new"
                json["older"] = "bridge"
            } else {
                json["cursor"] = "bridge"
                json["older"] = "rotated"
                rows[0]["text"] = "updated"
            }
            json["rows"] = rows
            return try JSONSerialization.data(withJSONObject: json)
        }
        return try sample.read(path)
    }
    #expect(next.history?.older == "h1")
    #expect(next.timeline.map(\.id) == ["b","new"])
    #expect(next.timeline.first?.text == "updated")
    let more = try await Conversations.load(.moreHistory, from: next) { try sample.read($0) }
    #expect(more.timeline.map(\.id) == ["a","b","new"])
}

@MainActor @Test func pollLargeGap() async throws {
    let sample = try ChatSample.load()
    let start = try await Conversations.load(.start, from: nil) { try sample.read($0) }
    var count = 0
    let next = try await Conversations.load(.poll, from: start) { path in
        if !path.contains("/slack7") { return try sample.read(path) }
        let data = try sample.read("/api/v1/chat/fern/threads/slack7")
        var json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        var rows = json["rows"] as! [[String: Any]]
        if count > 0 { json["cursor"] = "p\(count)" }
        count += 1
        guard count <= 4 else { throw ChatError.invalid }
        rows[0]["id"] = "m\(count)"
        json["rows"] = rows
        json["older"] = "p\(count)"
        return try JSONSerialization.data(withJSONObject: json)
    }
    #expect(next.timeline.map(\.id) == ["m4","m3","m2","m1"])
    #expect(next.history?.older == "p4")
}

@MainActor @Test func pairingOpensChatBeforeAdmin() async {
    let server = Backend()
    var requests = [String]()
    let desk = DeskSession { request in
        requests.append(request.url!.path)
        return try await server.handle(request)
    }
    await desk.openChat("test", port: "9898")
    #expect(desk.chat?.thread?.id == "slack7")
    #expect(!requests.contains("/api/v1/inbox"))
    #expect(desk.inbox == nil)
    await desk.refresh()
    #expect(desk.inbox != nil)
    #expect(desk.chat?.thread?.id == "slack7")
    let before = requests
    await desk.openChat("again", port: "9898")
    #expect(requests == before)
}

@MainActor @Test func rapidComposer() async throws {
    for status in [200, 503, 401] {
        let server = Backend(), desk = server.desk
        await desk.openChat("test", port: "9898")
        await desk.chatRead(.thread(nil))
        let target = try #require(desk.destination)
        server.postStatus = status
        server.duringSend = {
            for text in ["second", " third "] {
                desk.edit(text, at: target)
                await desk.compose(target)
                #expect(desk.draft(at: target).isEmpty)
                #expect(server.posts.count == 1)
            }
            desk.edit("still typing", at: target)
        }
        desk.edit("first", at: target)
        await desk.compose(target)
        if status == 401 {
            #expect(!desk.paired && desk.outgoing == nil)
            #expect(desk.draft(at: target).isEmpty)
            await desk.openChat("another", port: "9898")
            let fresh = try #require(desk.destination)
            server.postStatus = 200
            desk.edit("fresh", at: fresh)
            await desk.compose(fresh)
            #expect(server.posts.compactMap { $0["text"] as? String } == ["first", "fresh"])
            continue
        }
        if status == 503 {
            #expect(server.posts.count == 1)
            let failed = try #require(desk.outgoing)
            #expect(failed.state == .unconfirmed)
            server.postStatus = 200
            await desk.retrySubmission(failed.id)
            #expect(server.posts.dropFirst().first?["request_id"] as? String == failed.id.uuidString)
        }
        let posts = server.posts.suffix(3)
        #expect(posts.compactMap { $0["text"] as? String } == ["first", "second", " third "])
        #expect(Set(posts.compactMap { $0["request_id"] as? String }).count == 3)
        #expect(posts.first?["thread"] is NSNull)
        #expect(posts.compactMap { $0["thread"] as? String } == ["slack7", "slack7"])
        #expect(desk.outgoing == nil)
        let current = try #require(desk.destination)
        #expect(desk.draft(at: current) == "still typing")
    }
}

@MainActor @Test func queueAcrossPoll() async throws {
    let server = Backend(), desk = server.desk
    await desk.openChat("test", port: "9898")
    let target = try #require(desk.destination)
    desk.edit("one", at: target)
    server.interrupt = {
        #expect(desk.outgoing == nil)
        desk.edit("two", at: target)
        await desk.compose(target)
        #expect(desk.draft(at: target).isEmpty)
    }
    await desk.compose(target)
    #expect(server.posts.compactMap { $0["text"] as? String } == ["one", "two"])
}

@MainActor @Test func queueDismiss() async throws {
    let server = Backend(), desk = server.desk
    await desk.openChat("test", port: "9898")
    let target = try #require(desk.destination)
    desk.edit("one", at: target)
    server.postStatus = 403
    server.duringSend = {
        desk.edit("two", at: target)
        await desk.compose(target)
    }
    await desk.compose(target)
    let failed = try #require(desk.outgoing)
    desk.dismissChat(failed.id)
    #expect(desk.outgoing?.text == "two")
    #expect(desk.outgoing?.thread == "slack7")
    #expect(server.posts.count == 1)
}

@MainActor @Test func queuePartialFailure() async throws {
    let server = Backend(), desk = server.desk
    await desk.openChat("test", port: "9898")
    await desk.chatRead(.thread(nil))
    let target = try #require(desk.destination)
    desk.edit("one", at: target)
    server.duringSend = {
        desk.edit("two", at: target)
        await desk.compose(target)
        desk.edit("draft", at: target)
        server.duringSend = { server.postStatus = 503 }
    }
    await desk.compose(target)
    #expect(desk.outgoing?.state == .unconfirmed)
    #expect(desk.outgoing?.thread == "slack7")
    #expect(desk.chat?.thread?.id == "slack7")
    let current = try #require(desk.destination)
    #expect(desk.draft(at: current) == "draft")
}
