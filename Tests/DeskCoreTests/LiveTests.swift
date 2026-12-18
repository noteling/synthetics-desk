import Foundation
import Testing
@testable import DeskCore

@MainActor private final class Backend {
    let cookie = "desk=" + String(repeating: "aa", count: 32)
    var status = 200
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
    #expect(desk.chat?.timeline.map(\.text) == ["Would Friday work?"])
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
        #expect(desk.chat == nil)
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
