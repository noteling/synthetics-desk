import Foundation
import Testing
@testable import DeskCore

private let cookie = "desk=" + String(repeating: "ab", count: 32)
private let otherCookie = "desk=" + String(repeating: "cd", count: 32)

@MainActor private final class NameStore: SessionStore {
    struct Refused: Error {}
    var saved: SavedSession?
    var updates = 0
    var refusingUpdates = false
    init(_ saved: SavedSession? = nil) { self.saved = saved }
    func load() throws -> SavedSession? { saved }
    func save(_ session: SavedSession) throws { saved = session }
    func update(_ session: SavedSession) throws {
        updates += 1
        if refusingUpdates { throw Refused() }
        if saved != nil { saved = session }
    }
    func remove() throws { saved = nil }
    var names: [String]? { saved?.people?.map(\.name) }
}

@MainActor private final class Office {
    var up = true
    var people = [("ash", "Ash"), ("birch", "Birch")]
    var status = 200, timeline = 200
    var damaged = false
    var onPeople: (@MainActor () -> Void)?
    var paths = [String]()

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let path = request.url!.path
        paths.append(path)
        guard up else { throw URLError(.cannotConnectToHost) }
        func reply(_ code: Int, _ body: [String: Any]) throws -> (Data, HTTPURLResponse) {
            (try JSONSerialization.data(withJSONObject: body),
             HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil,
                             headerFields: ["Set-Cookie": cookie + "; HttpOnly"])!)
        }
        switch path {
        case "/pair": return try reply(303, [:])
        case "/api/v1/chat/employees":
            onPeople?()
            if damaged { return try reply(200, ["path": "/elsewhere"]) }
            return try reply(status, ["path": path, "rows": people.map {
                ["id": $0.0, "name": $0.1, "route": "configured"]
            }])
        case let path where path.hasSuffix("/timeline"): return try reply(timeline, ["path": path, "rows": [Any]()])
        default: return try reply(200, [:])
        }
    }
}

private func remembered(_ names: String..., key: String = cookie, port: UInt16 = 8766) throws -> SavedSession {
    var session = try #require(SavedSession(cookie: key, port: port))
    let people = names.compactMap { SavedPerson(id: $0.lowercased(), name: $0) }
    session.people = people.isEmpty ? nil : people
    return session
}

@MainActor @Test func savedNamesShowUntilTheFirstAnswer() async throws {
    let store = NameStore(try remembered("Ash", "Cedar")), office = Office()
    let desk = DeskSession(store: store, send: office.send)
    var shown = [String]()
    var opened = true
    office.onPeople = { shown = desk.savedPeople.map(\.name); opened = desk.chat != nil }
    await desk.resume()
    #expect(shown == ["Ash", "Cedar"])
    #expect(!opened) // Names nobody confirmed never become the chat.
    #expect(desk.savedPeople.isEmpty)
    #expect(desk.chat?.employees.rows.map(\.name) == ["Ash", "Birch"])
    #expect(store.names == ["Ash", "Birch"])
}

@MainActor @Test func savedNamesDoNotStopDeskFromOpeningChatByItself() async throws {
    let store = NameStore(try remembered("Ash")), office = Office()
    let desk = DeskSession(store: store, send: office.send)
    office.up = false
    await desk.resume()
    #expect(desk.unreachable && desk.savedPeople.map(\.name) == ["Ash"])
    office.up = true
    office.status = 503
    await desk.pollChat()
    #expect(desk.unreachable && desk.savedPeople.map(\.name) == ["Ash"] && store.names == ["Ash"])
    office.status = 200
    await desk.pollChat()
    #expect(!desk.unreachable && desk.chat != nil && desk.savedPeople.isEmpty)
}

@MainActor @Test(arguments: [403, 404, 409, 0])
func aRefusedPeopleReadRemovesTheNamesButNotTheLogin(status: Int) async throws {
    let bare = try remembered()
    // When Desk opens.
    let store = NameStore(try remembered("Ash", "Cedar")), office = Office()
    func refuse() { if status == 0 { office.damaged = true } else { office.status = status } }
    refuse()
    let opening = DeskSession(store: store, send: office.send)
    await opening.resume()
    #expect(opening.paired && opening.chat == nil && opening.savedPeople.isEmpty)
    #expect(store.saved == bare)

    // And while it is open.
    office.damaged = false
    office.status = 200
    let open = DeskSession(store: store, send: office.send)
    await open.resume()
    try #require(store.names == ["Ash", "Birch"])
    refuse()
    await open.pollPeople()
    #expect(open.paired && open.chat == nil && open.savedPeople.isEmpty)
    #expect(store.saved == bare)
    let writes = store.updates
    await open.chatRead(.start) // Refused again: nothing left to remove.
    #expect(store.updates == writes)
}

@MainActor @Test func aRefusedMessageReadKeepsTheNames() async throws {
    let store = NameStore(try remembered("Ash", "Birch")), office = Office()
    office.timeline = 403
    let desk = DeskSession(store: store, send: office.send)
    await desk.resume()
    #expect(desk.paired && desk.chat == nil)
    #expect(store.names == ["Ash", "Birch"])
}

@MainActor @Test func endingTheConnectionTakesTheNamesOffTheScreenToo() async throws {
    let store = NameStore(try remembered("Ash")), office = Office()
    office.up = false
    let desk = DeskSession(store: store, send: office.send)
    await desk.resume()
    try #require(desk.savedPeople.count == 1)
    desk.disconnect()
    #expect(desk.savedPeople.isEmpty && store.saved == nil)
    await desk.ending?.value

    store.saved = try remembered("Ash")
    office.up = true
    office.status = 401
    let ended = DeskSession(store: store, send: office.send)
    await ended.resume()
    #expect(!ended.paired && ended.savedPeople.isEmpty && store.saved == nil)
}

@MainActor @Test func aNewLoginStartsWithoutNames() async throws {
    let store = NameStore(try remembered("Someone", key: otherCookie)), office = Office()
    office.status = 503
    let bare = try remembered()
    let desk = DeskSession(store: store, send: office.send)
    await desk.openChat("code", port: "8766")
    #expect(desk.paired && desk.savedPeople.isEmpty)
    #expect(store.saved == bare)
}

@MainActor @Test func namesAreWrittenOnlyWhenTheyChange() async throws {
    let store = NameStore(try remembered("Ash", "Birch")), office = Office()
    let desk = DeskSession(store: store, send: office.send)
    await desk.resume()
    await desk.pollPeople()
    #expect(store.updates == 0)
    office.people = [("ash", "Ash"), ("birch", "Birke")]
    await desk.pollPeople()
    await desk.pollPeople()
    #expect(store.updates == 1 && store.names == ["Ash", "Birke"])
    office.people = [("ash", "Ash")]
    await desk.pollPeople()
    #expect(store.updates == 2 && store.names == ["Ash"])
}

@MainActor @Test func anotherDesksLoginIsNeverTouched() async throws {
    let others: [SavedSession?] = [try remembered("Elm", key: otherCookie), try remembered("Elm", port: 9898), nil]
    for other in others {
        let store = NameStore(try remembered("Ash", "Birch")), office = Office()
        let desk = DeskSession(store: store, send: office.send)
        await desk.resume()
        store.saved = other // Another open Desk connected again, or disconnected.
        office.people = [("ash", "Ash"), ("birch", "Birke")]
        await desk.pollPeople()
        #expect(store.saved == other)
        office.status = 403
        await desk.pollPeople()
        #expect(desk.chat == nil)
        #expect(store.saved == other)
        #expect(store.updates == 0)
    }
}

@MainActor @Test func namesThatCannotBeWrittenSayNothingAndAreNotRetriedAtEveryPoll() async throws {
    let store = NameStore(try remembered("Ash")), office = Office()
    store.refusingUpdates = true
    let desk = DeskSession(store: store, send: office.send)
    await desk.resume()
    await desk.pollPeople()
    await desk.pollPeople()
    #expect(desk.paired && desk.chat != nil && desk.message == nil && desk.chatError == nil)
    #expect(store.updates == 1 && store.names == ["Ash"])
}

@MainActor @Test func aNameThatCannotBeSavedCostsOnlyItself() async throws {
    let store = NameStore(try remembered()), office = Office()
    office.people = [("ash", "Ash"), ("long", String(repeating: "x", count: 201)), ("empty", ""), ("birch", "Birch")]
    let desk = DeskSession(store: store, send: office.send)
    await desk.resume()
    #expect(desk.chat?.employees.rows.count == 4)
    #expect(store.names == ["Ash", "Birch"])
    let written = try JSONEncoder().encode(try #require(store.saved))
    #expect(try JSONDecoder().decode(SavedSession.self, from: written) == store.saved)
}

@Test func damagedNamesNeverCostTheLogin() throws {
    let good: [String: Any] = ["id": "ash", "name": "Ash"]
    let damaged: [Any] = ["words", 7, NSNull(), ["id": "ash"], [good, 7] as [Any], [good, good], [Any](),
                          [["id": "../ash", "name": "Ash"]], [["id": "ash", "name": ""]],
                          [["id": "ash", "name": String(repeating: "x", count: 201)]],
                          (0...100).map { ["id": "p\($0)", "name": "P"] }]
    for people in damaged {
        let data = try JSONSerialization.data(withJSONObject: ["cookie": cookie, "port": 8766, "people": people])
        #expect(try JSONDecoder().decode(SavedSession.self, from: data) == remembered())
    }
    // What 0.3.0 saved, and what this version does.
    let old = try JSONSerialization.data(withJSONObject: ["cookie": cookie, "port": 8766])
    #expect(try JSONDecoder().decode(SavedSession.self, from: old) == remembered())
    let new = try JSONSerialization.data(withJSONObject: ["cookie": cookie, "port": 8766, "people": [good]])
    #expect(try JSONDecoder().decode(SavedSession.self, from: new) == remembered("Ash"))
}

@Test func onlyIDsAndNamesAreStored() throws {
    let rows = try JSONDecoder().decode([ChatEmployee].self, from: Data("""
    [{"id":"ash","name":"Ash","route":"configured","latest_reply_id":"reply",
      "processing":{"state":"queued","message_id":"msg"}}]
    """.utf8))
    var session = try remembered()
    func stored() throws -> NSDictionary {
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(session))
        return try #require(object as? NSDictionary)
    }
    let bare: [String: Any] = ["cookie": cookie, "port": 8766]
    #expect(try stored().isEqual(to: bare))
    session.people = SavedPerson.list(rows)
    let named: [String: Any] = ["cookie": cookie, "port": 8766, "people": [["id": "ash", "name": "Ash"]]]
    #expect(try stored().isEqual(to: named))

    let many = try JSONDecoder().decode([ChatEmployee].self, from: JSONSerialization.data(withJSONObject:
        (0..<150).map { ["id": "p\($0)", "name": "P\($0)", "route": "configured"] }))
    #expect(SavedPerson.list(many).map(\.id) == (0..<100).map { "p\($0)" })
}

@Test func savedNamesKeepHisOwnOrder() throws {
    let people = try #require(try remembered("Ash", "Birch", "Cedar").people)
    let his = try JSONEncoder().encode(["cedar", "gone", "ash"])
    #expect(DMOrder(people, saved: his).people.map(\.id) == ["cedar", "ash", "birch"])
}
