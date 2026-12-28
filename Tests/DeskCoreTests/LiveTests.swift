import Foundation
import Testing
@testable import DeskCore

@MainActor private final class Backend {
    let cookie = "desk=" + String(repeating: "aa", count: 32)
    var media: String?
    var download = "abc"
    var mime = "text/plain"
    var caption = ""
    var removals = [URLRequest]()
    var removalReceipt = #"{"receipt":"removed"}"#
    var downloads = [URLRequest]()
    var uploads = [URLRequest]()
    var uploadStatus = 200
    var uploadAuth = #"{"nonce":"fresh","token":"tok"}"#
    var metadata = #"{"handle":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","name":"a.txt","mime":"text/plain","size":3,"sha256":"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"}"#
    var status = 200
    var postStatus = 200
    var receiptIDs = [String]()
    var duringSend: (() async -> Void)?
    var posts = [[String: Any]]()
    var change = false
    var interrupt: (() async -> Void)?
    var paths = [String]()
    var signals = [URLRequest]()
    var auth = 200
    var onAuth: (() -> Void)?
    lazy var desk: DeskSession = DeskSession { [weak self] in
        guard let self else { throw CancellationError() }
        return try await self.handle($0)
    }
    func handle(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let mismatch = status == -1
        func reply(_ code: Int, _ data: Data) -> (Data, HTTPURLResponse) {
            (data, HTTPURLResponse(url: mismatch ? URL(string: "https://invalid.example")! : url,
                statusCode: code, httpVersion: nil, headerFields: ["Set-Cookie": self.cookie])!)
        }
        if url.path.hasPrefix("/api/v1/chat/fern/attachments/") {
            downloads.append(request)
            if let action = interrupt { interrupt = nil; await action() }
            return (Data(download.utf8), HTTPURLResponse(url: url, statusCode: status,
                httpVersion: nil, headerFields: ["Content-Type": mime])!)
        }
        switch url.path {
        case "/api/v1/chat/employees/fern/typing", "/api/v1/chat/employees/ash/typing":
            signals.append(request)
            if request.httpMethod == "GET" {
                onAuth?()
                return reply(auth, Data(#"{"nonce":"n\#(signals.count)","token":"t"}"#.utf8))
            }
            return reply(204, Data())
        case "/api/v1/chat/fern/remove":
            removals.append(request)
            if request.httpMethod == "GET" { return reply(auth, Data(uploadAuth.utf8)) }
            return reply(postStatus, Data(removalReceipt.utf8))
        case "/api/v1/chat/fern/attachments":
            uploads.append(request)
            if request.httpMethod == "GET" { return reply(200, Data(uploadAuth.utf8)) }
            return reply(uploadStatus, Data(metadata.utf8))
        case "/api/v1/chat/fern/send":
            if request.httpMethod == "POST" {
                posts.append(try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any])
                if let action = duringSend { duringSend = nil; await action() }
            }
            return reply(request.httpMethod == "GET" ? 200 : postStatus, Data((request.httpMethod == "GET"
                ? #"{"nonce":"n","token":"t"}"#
                : #"{"thread":"slack7","id":"\#(receiptIDs.isEmpty ? "a" : receiptIDs.removeFirst())","receipt":"accepted"}"#).utf8))
        case "/pair": return reply(303, Data())
        case "/api/v1/disconnect": return reply(200, Data())
        case "/api/v1/inbox": return reply(200, Data(#"{"needs_you":[],"worth_noticing":[],"blockers":[],"you_could":[]}"#.utf8))
        default:
            #expect(url.host == "127.0.0.1" && url.port == 9898)
            #expect(request.value(forHTTPHeaderField: "Cookie") == cookie)
            #expect(request.httpMethod == "GET")
            paths.append(url.path + (url.query.map { "?" + $0 } ?? ""))
            let page = try ChatSample.load().read(paths.last!)
            if let media, url.path.hasSuffix("/timeline") {
                var payload = try JSONSerialization.jsonObject(with: page) as! [String: Any]
                var rows = payload["rows"] as! [[String: Any]]
                if rows.isEmpty { return reply(200, page) }
                rows[0]["attachments"] = try JSONSerialization.jsonObject(with: Data(media.utf8))
                rows[0]["text"] = caption
                rows[0]["kind"] = "message"
                payload["rows"] = rows
                return reply(200, try JSONSerialization.data(withJSONObject: payload))
            }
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

@MainActor @Test func sidebarFreshness() async {
    let server = Backend(), desk = server.desk
    desk.setSidebarActive(true)
    await desk.pair("test", port: "9898")
    await desk.chatRead(.start)
    #expect(desk.sidebarInbox() != nil)
    #expect(desk.sidebarInbox(at: .now + .seconds(7)) == nil)
    desk.setSidebarActive(false)
    #expect(desk.sidebarInbox() == nil)
    await desk.pollPins()
    await desk.chatRead(.poll)
    desk.setSidebarActive(true)
    #expect(desk.sidebarInbox() == nil)
    await desk.pollPins()
    await desk.chatRead(.employee("ash"))
    #expect(desk.sidebarInbox() == nil)
    await desk.chatRead(.poll)
    #expect(desk.sidebarInbox() != nil)
    server.status = 503
    await desk.chatRead(.poll)
    server.status = 200
    await desk.chatRead(.employee("fern"))
    #expect(desk.chatError == nil)
    #expect(desk.sidebarInbox() == nil)
    await desk.chatRead(.poll)
    #expect(desk.sidebarInbox() != nil)
    server.interrupt = {
        desk.setSidebarActive(false)
        desk.setSidebarActive(true)
        await desk.pollPins()
    }
    await desk.chatRead(.poll)
    #expect(desk.sidebarInbox() == nil)
    await desk.chatRead(.poll)
    #expect(desk.sidebarInbox() != nil)
    desk.setSidebarActive(false)
    desk.setSidebarActive(true)
    await desk.chatRead(.poll)
    #expect(desk.sidebarInbox() == nil)
    await desk.pollPins()
    #expect(desk.sidebarInbox() != nil)
}

@MainActor @Test func sidebarSlowReads() async {
    let server = Backend(), desk = server.desk
    var now = ContinuousClock.now
    desk.sidebarTime = { now }
    desk.setSidebarActive(true)
    await desk.pair("test", port: "9898")
    now += .seconds(16)
    await desk.chatRead(.start)
    #expect(desk.sidebarInbox(at: now) == nil)
    await desk.pollPins()
    #expect(desk.sidebarInbox(at: now) != nil)
    server.interrupt = { now += .seconds(6) }
    await desk.chatRead(.poll)
    #expect(desk.sidebarInbox(at: now) == nil)
}

@MainActor @Test func livePages() async throws {
    let server = Backend(), desk = server.desk
    await desk.chatRead(.start)
    #expect(server.paths.isEmpty)
    await desk.pair("test", port: "9898")
    await desk.chatRead(.start)
    #expect(desk.chat?.history?.path == "/api/v1/chat/fern/timeline")
    await desk.chatRead(.moreHistory)
    server.paths.removeAll()
    await desk.chatRead(.poll)
    #expect(server.paths == ["/api/v1/chat/fern/timeline", "/api/v1/chat/employees"])
    #expect(desk.chat?.timeline.map(\.id) == ["c","a","b"])
    server.change = true
    await desk.chatRead(.poll)
    #expect(desk.chat?.timeline.map(\.text) == ["Attachment not shown", "Which day?", "Would Friday work?"])
    #expect(desk.chat?.history?.older == nil)
    await desk.chatRead(.employee("ash"))
    #expect(desk.chat?.history?.rows.isEmpty == true)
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
        if code == 401 { #expect(desk.message == "Your Desk session ended. Run Start Desk again to get a new code.") }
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
    #expect(desk.chat?.history?.rows.isEmpty == true)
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
    #expect(server.paths.count == count + 2 && desk.chatError == nil)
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
    await desk.chatRead(.employee("ash"))
    let ash = try #require(desk.destination)
    #expect(desk.draft(at: ash).isEmpty)
    await desk.compose(first)
    #expect(desk.outgoing == nil)
    #expect(desk.draft(at: first) == "thread")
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
    let new = try #require(desk.destination)
    desk.edit("   ", at: new)
    await desk.compose(new)
    #expect(desk.draft(at: new) == "   ")
    desk.edit("Which day?", at: new)
    server.paths.removeAll()
    await desk.compose(new)
    #expect(desk.draft(at: new).isEmpty)
    #expect(server.paths == ["/api/v1/chat/fern/timeline", "/api/v1/chat/employees"])
    #expect(desk.outgoing == nil)
    await desk.chatRead(.moreHistory)
    #expect(desk.outgoing == nil)
}

@Test func composeMatch() throws {
    var sent = ChatSubmission(employee: "fern", thread: "slack7", text: "Which day?")
    let sample = try ChatSample.load()
    var page = try sample.history("fern")
    try page.more(using: sample.read)
    let row = page.rows[1]
    sent.state = .accepted(thread: "slack7", id: "a")
    #expect(sent.matches(row, employee: "fern"))
    #expect(!sent.matches(row, employee: "ash"))
    sent.state = .accepted(thread: "slack7", id: "b")
    #expect(!sent.matches(row, employee: "fern"))
    #expect(!sent.matches(page.rows[0], employee: "fern"))
    sent.state = .unconfirmed
    #expect(!sent.matches(row, employee: "fern"))
    let echo = ChatMessage(id: "z", time: "", text: sent.text, channel: "Desk",
                           direction: .human, kind: .message, receipt: .accepted,
                           parent: nil, request_id: sent.id)
    #expect(sent.matches(echo, employee: "fern"))
    #expect(!sent.matches(echo, employee: "ash"))
}

@MainActor @Test func composeWhilePending() async throws {
    let server = Backend(), desk = server.desk
    await desk.pair("test", port: "9898")
    await desk.chatRead(.start)
    let target = try #require(desk.destination)
    desk.edit("first", at: target)
    server.duringSend = { desk.edit("next", at: target) }
    await desk.compose(target)
    server.duringSend = nil
    let current = try #require(desk.destination)
    #expect(desk.draft(at: current) == "next")
    #expect(current == target)
    desk.edit("second", at: current)
    await desk.compose(current)
    #expect(server.posts.last?["text"] as? String == "second")
    #expect(server.posts.last?["thread"] is NSNull)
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
    #expect(server.paths == ["/api/v1/chat/fern/timeline", "/api/v1/chat/employees"])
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
    #expect(desk.chat?.timeline.map(\.id) == ["c","a","b"])
    #expect(desk.chatError == .unavailable)
    server.status = 200
    await desk.chatRead(.poll)
    #expect(desk.chatError == nil)
    server.status = 503
    await desk.chatRead(.employee("ash"))
    #expect(desk.chat == nil)
}

@MainActor @Test func pollBridge() async throws {
    let sample = try ChatSample.load()
    let start = try await Conversations.load(.start, from: nil) { try sample.read($0) }
    let next = try await Conversations.load(.poll, from: start) { path in
        if path.hasSuffix("/timeline") || path.hasSuffix("?older=bridge") {
            let data = try sample.read("/api/v1/chat/fern/timeline")
            var json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            var rows = json["rows"] as! [[String: Any]]
            if path.hasSuffix("/timeline") {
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
    #expect(more.timeline.map(\.id) == ["c","a","b","new"])
}

@MainActor @Test func pollLargeGap() async throws {
    let sample = try ChatSample.load()
    let start = try await Conversations.load(.start, from: nil) { try sample.read($0) }
    var count = 0
    let next = try await Conversations.load(.poll, from: start) { path in
        if !path.contains("/timeline") { return try sample.read(path) }
        let data = try sample.read("/api/v1/chat/fern/timeline")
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
    #expect(desk.chat?.history?.path == "/api/v1/chat/fern/timeline")
    #expect(!requests.contains("/api/v1/inbox"))
    #expect(desk.inbox == nil)
    await desk.refresh()
    #expect(desk.inbox != nil)
    #expect(desk.chat?.history?.path == "/api/v1/chat/fern/timeline")
    let before = requests
    await desk.openChat("again", port: "9898")
    #expect(requests == before)
}

@MainActor @Test func rapidComposer() async throws {
    for status in [200, 503, 401] {
        let server = Backend(), desk = server.desk
        await desk.openChat("test", port: "9898")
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
    #expect(desk.outgoing?.thread == nil)
    #expect(server.posts.count == 1)
}

@MainActor @Test func queuePartialFailure() async throws {
    let server = Backend(), desk = server.desk
    await desk.openChat("test", port: "9898")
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
    #expect(desk.chat?.history?.path == "/api/v1/chat/fern/timeline")
    let current = try #require(desk.destination)
    #expect(desk.draft(at: current) == "draft")
}

@MainActor private func eventually(_ condition: () -> Bool) async -> Bool {
    let limit = ContinuousClock.now + .milliseconds(500)
    while !condition() && ContinuousClock.now < limit { await Task.yield() }
    return condition()
}

@MainActor @Test func typingWireAndSubmit() async throws {
    let server = Backend(), desk = server.desk
    await desk.openChat("sample", port: "9898")
    let target = try #require(desk.destination)
    desk.edit("draft", at: target)
    desk.edit("private", at: target)
    #expect(await eventually { server.signals.count >= 2 })
    await desk.compose(target)
    #expect(await eventually { server.signals.count >= 4 })
    #expect(server.posts.count == 1)
    #expect(server.signals.map(\.httpMethod) == ["GET","POST","GET","POST"])
    for (i, request) in server.signals.enumerated() {
        let origin = "http://127.0.0.1:9898"
        #expect(request.url?.absoluteString == origin + "/api/v1/chat/employees/fern/typing")
        #expect(request.value(forHTTPHeaderField: "Cookie") == server.cookie)
        if i % 2 == 0 { #expect(request.httpBody == nil); continue }
        #expect(request.value(forHTTPHeaderField: "Origin") == origin)
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "X-Desk-Nonce") == "n\(i)")
        #expect(request.value(forHTTPHeaderField: "X-Desk-Token") == "t")
        #expect(request.httpBody == Data("{\"typing\":\(i == 1)}".utf8))
    }
}

@MainActor @Test func typingSwitch() async throws {
    let server = Backend(), desk = server.desk
    await desk.openChat("sample", port: "9898")
    let old = try #require(desk.destination)
    desk.edit("a", at: old)
    #expect(await eventually { server.signals.count >= 2 })
    await desk.chatRead(.employee("ash"))
    desk.edit("late", at: old)
    desk.edit("b", at: try #require(desk.destination))
    #expect(await eventually { server.signals.count >= 6 })
    let posts = server.signals.filter { $0.httpMethod == "POST" }
    #expect(posts.map { $0.url!.deletingLastPathComponent().lastPathComponent } == ["fern","fern","ash"])
    #expect(posts.map { $0.httpBody } == [true,false,true].map { Data("{\"typing\":\($0)}".utf8) })
}

@MainActor @Test func typingDisconnectDuringNonce() async throws {
    let server = Backend(), desk = server.desk
    await desk.openChat("sample", port: "9898")
    server.onAuth = { desk.disconnect() }
    desk.edit("private", at: try #require(desk.destination))
    #expect(await eventually { !desk.paired })
    await desk.openChat("other", port: "9898")
    #expect(server.signals.map(\.httpMethod) == ["GET"])
}

@MainActor @Test func typingExpiry() async throws {
    let server = Backend(), desk = server.desk
    await desk.openChat("sample", port: "9898")
    server.auth = 401
    desk.edit("private", at: try #require(desk.destination))
    #expect(await eventually { !desk.paired })
    #expect(desk.destination == nil)
}

// A stop can queue behind a nonce request. Allow the three-second signal
// deadline plus scheduling slack, but finish as soon as the POST arrives.
@MainActor private func waitForSignals(_ count: Int, from server: Backend) async throws {
    let limit = ContinuousClock.now + .seconds(4)
    while server.signals.count < count && ContinuousClock.now < limit {
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(server.signals.count == count)
}

@MainActor @Test func typingIdleStop() async throws {
    let server = Backend()
    let gate = AsyncStream<Void>.makeStream()
    defer { gate.continuation.finish() }
    var requested: Duration?
    let desk = DeskSession(sleepForIdle: { duration in
        requested = duration
        for await _ in gate.stream { break }
    }, send: server.handle)
    await desk.openChat("sample", port: "9898")
    desk.edit("a", at: try #require(desk.destination))
    // Keep the real pulse clock. Release the sleeper only once the edit is
    // three seconds old, independent of when its queued task actually ran.
    try await Task.sleep(for: .seconds(3))
    try await waitForSignals(2, from: server)
    #expect(server.signals.last?.httpBody == Data(#"{"typing":true}"#.utf8))
    gate.continuation.yield(())
    try await waitForSignals(4, from: server)
    #expect(requested == .seconds(3))
    #expect(server.signals.map(\.httpMethod) == ["GET","POST","GET","POST"])
    #expect(server.signals.last?.httpBody == Data(#"{"typing":false}"#.utf8))
}

@MainActor @Test func typingClearDuringNonce() async throws {
    let server = Backend(), desk = server.desk
    await desk.openChat("sample", port: "9898")
    let target = try #require(desk.destination)
    server.onAuth = { desk.edit("", at: target) }
    desk.edit("draft", at: target)
    try await waitForSignals(3, from: server)
    #expect(server.signals.map(\.httpMethod) == ["GET","GET","POST"])
    #expect(server.signals.last?.httpBody == Data(#"{"typing":false}"#.utf8))
}

@MainActor private func prepared(_ server: Backend) async throws -> DeskSession.Destination {
    let desk = server.desk
    await desk.pair("test", port: "9898")
    await desk.chatRead(.start)
    let target = try #require(desk.destination)
    desk.attach(try DraftFile(name: "a.txt", bytes: Data("abc".utf8)), at: target)
    return target
}

@MainActor @Test func uploadAndRetry() async throws {
    let server = Backend(), desk = server.desk
    let target = try await prepared(server)
    #expect(server.uploads.isEmpty)
    server.uploadStatus = 503
    await desk.compose(target)
    let item = try #require(desk.outgoing)
    #expect(item.state == .notSent && server.posts.isEmpty)
    #expect(desk.file(at: target) == nil)
    server.uploadStatus = 200
    server.postStatus = 503
    await desk.retrySubmission(item.id)
    #expect(desk.outgoing?.state == .unconfirmed)
    server.postStatus = 200
    await desk.retrySubmission(item.id)
    #expect(desk.outgoing == nil)
    #expect(server.uploads.map(\.httpMethod) == ["GET","POST","GET","POST"])
    var ids = Set<UUID>()
    for request in server.uploads {
        func header(_ name: String) -> String? { request.value(forHTTPHeaderField: name) }
        #expect(header("Cookie") == server.cookie)
        guard request.httpMethod == "POST" else { continue }
        #expect(header("Origin") == "http://127.0.0.1:9898")
        #expect(header("Content-Type") == "text/plain")
        #expect(header("Content-Length") == "3")
        #expect(header("X-Desk-Name") == "YS50eHQ")
        #expect(header("X-Desk-Nonce") == "fresh")
        #expect(header("X-Desk-Token") == "tok")
        ids.insert(try #require(UUID(uuidString: header("X-Desk-Upload-ID") ?? "")))
        #expect(request.httpBody == Data("abc".utf8))
    }
    #expect(ids.count == 1)
    #expect(server.posts.count == 2)
    for body in server.posts {
        #expect(body["text"] as? String == "")
        #expect(body["request_id"] as? String == item.id.uuidString)
        #expect(body["attachment_handle"] as? String == String(repeating: "a", count: 64))
    }
}

@MainActor @Test func uploadRefusesMismatch() async throws {
    for key in ["aaaaaaaa", "a.txt", "text/plain", ":3", "ba7816", "auth", "401", "413"] {
        let server = Backend(), desk = server.desk
        let target = try await prepared(server)
        desk.edit("caption", at: target)
        if key == "auth" { server.uploadAuth = #"{"nonce":"n\r","token":"t"}"# }
        else if let code = Int(key) { server.uploadStatus = code }
        else { server.metadata = server.metadata.replacingOccurrences(of: key, with: key == ":3" ? ":4" : "INVALID!") }
        await desk.compose(target)
        #expect(server.posts.isEmpty)
        if key == "auth" { #expect(server.uploads.count == 1) }
        if key == "401" { #expect(!desk.paired && desk.outgoing == nil) }
        else if key == "413" { #expect(desk.outgoing?.state == .rejected(413)) }
        else { #expect(desk.outgoing?.state == .notSent) }
    }
}

@MainActor @Test func uploadFIFO() async throws {
    let server = Backend(), desk = server.desk
    let target = try await prepared(server)
    let file = try #require(desk.file(at: target))
    desk.attach(nil, at: target)
    desk.edit("first", at: target)
    server.duringSend = {
        desk.attach(file, at: target)
        await desk.compose(target)
        #expect(server.uploads.isEmpty)
        desk.edit("third", at: target)
    }
    await desk.compose(target)
    try #require(server.posts.count == 2)
    #expect(server.posts[0]["attachment_handle"] == nil)
    #expect(server.posts[1]["attachment_handle"] != nil)
    #expect(server.posts[1]["thread"] as? String == "slack7")
    #expect(desk.draft(at: target) == "third")
    desk.attach(file, at: target)
    await desk.chatRead(.employee("ash"))
    let ash = try #require(desk.destination)
    desk.attach(file, at: target)
    #expect(desk.file(at: ash) == nil)
    desk.disconnect()
    #expect(desk.file(at: target) == nil)
}

@MainActor @Test func committedMedia() async throws {
    let server = Backend(), desk = server.desk
    server.media = "[\(server.metadata)]"
    await desk.pair("test", port: "9898")
    await desk.chatRead(.start)
    let target = try #require(desk.destination)
    let row = try #require(desk.chat?.timeline.last)
    #expect(row.text == "")
    let file = try #require(await desk.download(row, at: target))
    #expect(file.name == "a.txt" && file.bytes == Data("abc".utf8))
    let request = try #require(server.downloads.first)
    #expect(request.httpMethod == "GET" && request.value(forHTTPHeaderField: "Cookie") == server.cookie)
    #expect(request.url?.path == "/api/v1/chat/fern/attachments/" + String(repeating: "a", count: 64))
    server.download = "abd"
    #expect(await desk.download(row, at: target) == nil)
    server.download = "abc"
    server.mime = "image/png"
    #expect(await desk.download(row, at: target) == nil)
    server.mime = "text/plain"
    server.status = 404
    #expect(await desk.download(row, at: target) == nil)
    server.status = 200
    server.interrupt = { await desk.chatRead(.employee("ash")) }
    #expect(await desk.download(row, at: target) == nil)
    await desk.chatRead(.employee("fern"))
    server.status = 401
    #expect(await desk.download(row, at: target) == nil)
    #expect(!desk.paired)
}

@MainActor @Test func unavailableMediaKeepsRow() async throws {
    let server = Backend(), desk = server.desk
    await desk.pair("test", port: "9898")
    for bad in ["[{}]", "[\(server.metadata),\(server.metadata)]",
                "[\(server.metadata.replacingOccurrences(of: "aaaa", with: "../."))]"] {
        server.media = bad
        await desk.chatRead(.start)
        let row = try #require(desk.chat?.timeline.last)
        #expect(row.mediaUnavailable)
        let target = try #require(desk.destination)
        #expect(await desk.download(row, at: target) == nil)
        #expect(server.downloads.isEmpty)
    }
}

@MainActor private func removalFixture(_ caption: String = "") async throws
    -> (Backend, DeskSession, DeskSession.Destination, ChatMessage) {
    let server = Backend(), desk = server.desk
    await desk.pair("test", port: "9898")
    await desk.chatRead(.start)
    server.caption = caption
    server.media = "[\(server.metadata)]"
    await desk.chatRead(.moreHistory)
    server.media = nil
    let row = try #require(desk.chat?.timeline.first { $0.id == "a" })
    return (server, desk, try #require(desk.destination), row)
}

@MainActor @Test func removeOlderFile() async throws {
    for caption in ["", "Look here"] {
        let (server, desk, target, row) = try await removalFixture(caption)
        server.paths.removeAll()
        if caption.isEmpty { server.status = 503 }
        #expect(await desk.removeFile(row, at: target))
        #expect(server.removals.map(\.httpMethod) == ["GET", "POST"])
        let post = try #require(server.removals.last)
        #expect(post.value(forHTTPHeaderField: "Cookie") == server.cookie)
        #expect(post.value(forHTTPHeaderField: "Origin") == "http://127.0.0.1:9898")
        #expect(post.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try JSONDecoder().decode([String:String].self, from: try #require(post.httpBody))
        #expect(body == ["nonce":"fresh", "token":"tok", "handle":String(repeating: "a", count: 64)])
        #expect(server.paths.first == "/api/v1/chat/fern/timeline")
        let updated = try #require(desk.chat?.timeline.first { $0.id == row.id })
        #expect(updated.media == nil && updated.kind == .message)
        #expect(updated.text == (caption.isEmpty ? "file removed" : "Look here\nfile removed"))
        #expect(await desk.download(row, at: target) == nil)
        #expect(!(await desk.removeFile(row, at: target)))
        #expect(server.removals.count == 2)
    }
}

@MainActor @Test func removeWrongTarget() async throws {
    let (server, desk, old, row) = try await removalFixture()
    desk.disconnect()
    server.media = "[\(server.metadata)]"
    await desk.pair("test", port: "9898")
    await desk.chatRead(.start)
    await desk.chatRead(.moreHistory)
    let current = try #require(desk.destination)
    let incoming = try #require(desk.chat?.timeline.last)
    #expect(!(await desk.removeFile(incoming, at: current)))
    #expect(!(await desk.removeFile(row, at: old)))
    #expect(server.removals.isEmpty)
}

@MainActor @Test func removeNeedsReceipt() async throws {
    for failure in ["auth", "expired", "receipt", "status"] {
        let (server, desk, target, row) = try await removalFixture()
        switch failure {
        case "auth": server.uploadAuth = #"{"nonce":"","token":"t"}"#
        case "expired": server.postStatus = 401
        case "receipt": server.removalReceipt = #"{"receipt":"accepted"}"#
        default: server.postStatus = 403
        }
        #expect(!(await desk.removeFile(row, at: target)))
        #expect(server.removals.count == (failure == "auth" ? 1 : 2))
        #expect(desk.paired == (failure != "expired"))
        if desk.paired { #expect(desk.chat?.timeline.contains(row) == true) }
    }
}

@MainActor @Test func removeDuringDownload() async throws {
    let (server, desk, target, row) = try await removalFixture()
    server.interrupt = { _ = await desk.removeFile(row, at: target) }
    #expect(await desk.download(row, at: target) == nil)
}

@MainActor @Test func uploadRefusalCopy() async throws {
    let size = "This file is too large; choose a file of 10 MiB or less."
    let cap = "There isn’t enough attachment space in this chat; remove an older file or try a smaller one."
    let type = "The server didn’t accept this file type."
    let fallback = "Try a smaller file or remove an older file to free up attachment space."
    for (code, message, expected) in [
        (413, size, size), (413, cap, cap), (415, type, type),
        (413, "private server details", fallback), (413, type, fallback),
        (415, cap, type), (415, "private server details", type)
    ] {
        let server = Backend(), desk = server.desk
        let target = try await prepared(server)
        server.uploadStatus = code
        server.metadata = #"{"error":"error","message":"\#(message)"}"#
        await desk.compose(target)
        let sent = try #require(desk.outgoing)
        #expect(sent.state == .rejected(code))
        #expect(server.posts.isEmpty)
        let copy = sent.uploadRefusal
        #expect(copy == expected)
    }
}

@MainActor @Test func genericFileRoundTrip() async throws {
    let server = Backend(), desk = server.desk
    server.mime = "application/octet-stream"
    server.metadata = server.metadata.replacingOccurrences(of: "a.txt", with: "archive.zip")
        .replacingOccurrences(of: "text/plain", with: server.mime)
    server.media = "[\(server.metadata)]"
    await desk.pair("test", port: "9898")
    await desk.chatRead(.start)
    let target = try #require(desk.destination)
    let row = try #require(desk.chat?.timeline.last)
    #expect(server.downloads.isEmpty)
    let bytes = Data("abc".utf8)
    #expect(await desk.download(row, at: target)?.bytes == bytes)
    server.download = "abd"
    #expect(await desk.download(row, at: target) == nil)
    desk.attach(try DraftFile(name: "archive.zip", bytes: bytes), at: target)
    #expect(server.uploads.isEmpty)
    await desk.compose(target)
    #expect(server.uploads.last?.value(forHTTPHeaderField: "Content-Type") == server.mime)
    #expect(server.uploads.last?.httpBody == bytes)
    #expect(server.posts.first?["attachment_handle"] as? String == String(repeating: "a", count: 64))
}

@MainActor @Test func genericDownloadStaysOpaque() async throws {
    let server = Backend(), desk = server.desk
    server.mime = "application/octet-stream"
    server.metadata = server.metadata.replacingOccurrences(of: "text/plain", with: server.mime)
    server.media = "[\(server.metadata)]"
    await desk.pair("test", port: "9898")
    await desk.chatRead(.start)
    let target = try #require(desk.destination)
    let row = try #require(desk.chat?.timeline.last)
    #expect(await desk.download(row, at: target)?.mime == server.mime)
    // Do not accept an upload receipt that silently changes MIME.
    desk.attach(try DraftFile(name: "a.txt", bytes: Data("abc".utf8)), at: target)
    await desk.compose(target)
    #expect(server.posts.isEmpty)
}

// On the old path the only local copy visible to Chat was outgoing.
@MainActor @Test func continuousSend() async throws {
    let server = Backend(), desk = server.desk
    await desk.openChat("test", port: "9898")
    let target = try #require(desk.destination)
    server.receiptIDs = ["c", "a", "later"]
    func check(_ texts: [String]) {
        #expect(desk.chat?.timeline.map(\.id) == ["b"])
        #expect(desk.localBubbles(for: "fern").map(\.text) == texts)
    }
    server.duringSend = {
        check(["first"])
        desk.edit("second", at: target)
        await desk.compose(target)
        check(["first", "second"])
    }
    server.interrupt = {
        check(["first", "second"])
        #expect(desk.localBubbles(for: "ash").isEmpty)
    }
    desk.edit("first", at: target)
    await desk.compose(target)
    check(["first", "second"]) // first poll lacks echo
    await desk.chatRead(.moreHistory) // fixture contains accepted human IDs c and a
    #expect(desk.localBubbles(for: "fern").isEmpty)
    #expect(desk.chat?.timeline.map(\.id) == ["c", "a", "b"])

    desk.edit("third", at: target)
    await desk.compose(target)
    #expect(desk.localBubbles(for: "fern").map(\.text) == ["third"])
    desk.disconnect()
    await desk.openChat("new", port: "9898")
    #expect(desk.localBubbles(for: "fern").isEmpty)
}
