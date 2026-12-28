import Foundation
import Testing
@testable import DeskCore

private let cookie = "desk=" + String(repeating: "ab", count: 32)

@MainActor private final class MemoryStore: SessionStore {
    struct Refused: Error {}
    var saved: SavedSession?
    var refusing = false
    func load() throws -> SavedSession? { if refusing { throw Refused() }; return saved }
    func save(_ session: SavedSession) throws { if refusing { throw Refused() }; saved = session }
    func update(_ session: SavedSession) throws { if refusing { throw Refused() }; if saved != nil { saved = session } }
    func remove() throws { if refusing { throw Refused() }; saved = nil }
}

@MainActor private final class Server {
    var up = true
    var status = 200
    var requests = [URLRequest]()
    var paths: [String] { requests.map { $0.url!.path } }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        guard up else { throw URLError(.cannotConnectToHost) }
        func reply(_ code: Int, _ data: Data) -> (Data, HTTPURLResponse) {
            (data, HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil,
                                   headerFields: ["Set-Cookie": cookie + "; HttpOnly; Max-Age=2592000"])!)
        }
        let path = request.url!.path
        if path == "/pair" { return reply(303, Data()) }
        if path == "/api/v1/disconnect" { return reply(200, Data(#"{"receipt":"disconnected"}"#.utf8)) }
        guard status == 200 else { return reply(status, Data()) }
        if path == "/api/v1/inbox" {
            return reply(200, Data(#"{"needs_you":[],"worth_noticing":[],"blockers":[],"you_could":[]}"#.utf8))
        }
        return reply(200, try ChatSample.load().read(path + (request.url!.query.map { "?" + $0 } ?? "")))
    }
}

@MainActor @Test func reopenGoesStraightToChat() async {
    let store = MemoryStore(), server = Server()
    let first = DeskSession(store: store, send: server.send)
    await first.resume()
    #expect(!first.paired && server.requests.isEmpty)
    await first.openChat("one-code", port: "9898")
    #expect(first.chat != nil)
    #expect(server.requests.first?.httpBody == Data("code=one%2Dcode&keep=1".utf8))
    #expect(store.saved?.cookie == cookie && store.saved?.port == 9898)

    server.requests = []
    let second = DeskSession(store: store, send: server.send)
    await second.resume()
    #expect(second.paired && second.chat != nil && second.message == nil)
    #expect(!server.paths.contains("/pair"))
    #expect(server.requests.allSatisfy { $0.url?.port == 9898 && $0.url?.host == "127.0.0.1" })
    #expect(server.requests.allSatisfy { $0.value(forHTTPHeaderField: "Cookie") == cookie })
}

@MainActor @Test func reopenBeforeTheServiceIsUp() async {
    let store = MemoryStore(), server = Server()
    store.saved = SavedSession(cookie: cookie, port: 8766)
    server.up = false
    let desk = DeskSession(store: store, send: server.send)
    await desk.resume()
    #expect(desk.unreachable && desk.paired)
    await desk.pollChat()
    #expect(desk.unreachable && store.saved != nil)
    server.up = true
    await desk.pollChat()
    #expect(!desk.unreachable && desk.chat != nil)
    #expect(!server.paths.contains("/pair"))
}

@MainActor @Test func aServerErrorKeepsTheSavedSession() async {
    let store = MemoryStore(), server = Server()
    store.saved = SavedSession(cookie: cookie, port: 8766)
    for status in [500, 503, 403] {
        server.status = status
        let desk = DeskSession(store: store, send: server.send)
        await desk.resume()
        #expect(desk.paired && desk.chat == nil && store.saved != nil)
    }
}

@MainActor @Test func aServerThatCannotCheckKeepsAnOpenDeskConnected() async {
    let store = MemoryStore(), server = Server()
    let desk = DeskSession(store: store, send: server.send)
    await desk.openChat("code", port: "8766")
    server.status = 503
    await desk.pollChat()
    await desk.pollPins()
    await desk.refresh()
    if let target = desk.destination {
        desk.edit("hello", at: target)
        await desk.compose(target)
    }
    #expect(desk.paired && store.saved != nil)
    desk.dismissChat(desk.outgoing?.id ?? UUID())
    server.status = 200
    await desk.pollChat()
    #expect(desk.chat != nil && desk.chatError == nil)
    server.status = 401
    await desk.pollPins()
    #expect(!desk.paired && store.saved == nil)
}

@MainActor @Test func anEndedSessionIsForgottenAndSaysSo() async {
    let store = MemoryStore(), server = Server()
    store.saved = SavedSession(cookie: cookie, port: 8766)
    server.status = 401
    let desk = DeskSession(store: store, send: server.send)
    await desk.resume()
    #expect(!desk.paired && store.saved == nil)
    #expect(desk.message == "Your Desk session ended. Run Start Desk again to get a new code.")
}

@MainActor @Test func disconnectForgetsHereAndOnTheServer() async {
    for up in [true, false] {
        let store = MemoryStore(), server = Server()
        let desk = DeskSession(store: store, send: server.send)
        await desk.openChat("code", port: "9898")
        server.requests = []
        server.up = up
        desk.disconnect()
        #expect(!desk.paired && store.saved == nil && desk.message == nil)
        await desk.ending?.value
        #expect(server.paths == ["/api/v1/disconnect"])
        let request = server.requests.first
        #expect(request?.httpMethod == "POST" && request?.url?.port == 9898)
        #expect(request?.value(forHTTPHeaderField: "Cookie") == cookie)
        #expect(request?.value(forHTTPHeaderField: "Origin") == "http://127.0.0.1:9898")
        let next = DeskSession(store: store, send: server.send)
        await next.resume()
        #expect(!next.paired)
    }
}

@MainActor @Test func storeFailuresAreVisible() async {
    let store = MemoryStore(), server = Server()
    store.refusing = true
    let desk = DeskSession(store: store, send: server.send)
    await desk.resume()
    #expect(desk.message == "Desk couldn’t read its saved connection. Connect with a new code.")
    await desk.openChat("code", port: "8766")
    #expect(desk.chat != nil)
    #expect(desk.message == "Connected, but Desk couldn’t save this connection. You’ll need a new code after you quit.")
    desk.disconnect()
    #expect(!desk.paired)
    #expect(desk.message?.hasPrefix("Disconnected, but Desk couldn’t remove") == true)
    await desk.ending?.value
}

@Test func savedSessionRejectsAnythingElse() throws {
    for bad in ["", "desk=bad", "other" + cookie.dropFirst(5), cookie + "a", "desk=" + String(repeating: "g", count: 64),
                "desk=" + String(repeating: "a", count: 62) + "\r\n"] {
        #expect(SavedSession(cookie: bad, port: 1) == nil)
        let data = try JSONSerialization.data(withJSONObject: ["cookie": bad, "port": 1])
        #expect(throws: (any Error).self) { try JSONDecoder().decode(SavedSession.self, from: data) }
    }
    #expect(SavedSession(cookie: cookie, port: 0) == nil)
}
