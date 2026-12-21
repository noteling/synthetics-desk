import Foundation
import Testing
@testable import DeskCore

@MainActor private final class GroupWire {
    var status = 409
    var prior = false
    var off = false
    var refusal = 0
    var leave = false
    var calls = 0
    var rotate = false
    var bad = ""
    var failures = 1
    var first = 0
    lazy var desk: DeskSession = DeskSession { [unowned self] request in
        let url = request.url!
        let cookie = "desk=" + String(repeating: "a", count: 64)
        func reply(_ code: Int, _ body: String = "") -> (Data, HTTPURLResponse) {
            (Data(body.utf8), HTTPURLResponse(url: url, statusCode: code, httpVersion: nil,
                                              headerFields: ["Set-Cookie":cookie])!)
        }
        if url.path == "/pair" { return reply(303) }
        if url.path == "/api/v1/inbox" { return reply(200, #"{"needs_you":[],"worth_noticing":[],"blockers":[],"you_could":[]}"#) }
        #expect(request.value(forHTTPHeaderField: "Cookie") == cookie)
        #expect(request.httpMethod == "GET")
        calls += 1
        if rotate {
            desk.disconnect()
            await desk.pair("new")
        }
        if url.path == "/api/v1/chat/groups" {
            if off { return reply(404) }
            if refusal == 403 { return reply(403) }
            return reply(200, """
            {"path":"\(url.path)","older":null,"cursor":null,"rows":[
            {"name":"Crew","id":"g","members":["a","b"],"names":{"a":"Alex"},"latest_id":"r101","request_id":\(prior ? "null" : "\"12345678-1234-1234-1234-123456789012\"")}]}
            """)
        }
        #expect(url.path == "/api/v1/chat/groups/g/timeline")
        if leave { desk.showGroup(nil) }
        if refusal == 404 { return reply(404) }
        let more = url.query != nil
        if more {
            #expect(url.query == "older=next")
            if failures > 0 { failures -= 1; return reply(status) }
        } else { first += 1 }
        let state = first == 1 ? "queued" : "slow"
        let rows = (more ? 1...1 : 2...101).reversed().map { n in
            """
            {"id":"r\(n)","seq":\(bad == "seq" ? 1 : n),"time":"now","author":"\(bad == "author" ? "x" : "human")","text":"hello","parent":null,
            "mentions":["\(bad == "mention" ? "x" : "a")"],"request_id":null,
            "delivery":[{"employee":"a","state":"\(state)","turn":"waiting"},{"employee":"\(bad == "duplicate" ? "a" : "b")","state":"delivered","turn":null}]}
            """
        }.joined(separator: ",")
        return reply(200, """
        {"path":"\(url.path)","cursor":\(more ? "\"next\"" : "null"),"older":\(more ? "null" : "\"next\""),"rows":[\(rows)]}
        """)
    }
}

@MainActor @Test(arguments: [409,404]) func groupRestart(status: Int) async throws {
    let w = GroupWire()
    w.status = status
    await w.desk.pair("test")
    let groups = try await w.desk.readGroups()
    let group = try #require(groups.first)
    #expect(group.label("b") == "Member")
    #expect(group.label("human") == "You")
    let rows = try await w.desk.readTimeline(group)
    #expect(rows.count == 101)
    #expect(rows.first?.delivery.first?.state == .slow)
    #expect(w.calls == 5)
    w.failures = 3
    await #expect(throws: ChatError.restart) { try await w.desk.readTimeline(group) }
    #expect(w.calls == 9)
}

@MainActor @Test func groupRotation() async throws {
    let w = GroupWire()
    await w.desk.pair("test")
    let groups = try await w.desk.readGroups()
    let group = try #require(groups.first)
    w.rotate = true
    await #expect(throws: CancellationError.self) { try await w.desk.readGroups() }
    w.rotate = false
    await #expect(throws: CancellationError.self) { try await w.desk.readTimeline(group) }
    #expect(w.calls == 2)
}

@MainActor @Test(arguments: ["seq","author","mention","duplicate"]) func groupValidation(bad: String) async throws {
    let w = GroupWire()
    w.bad = bad
    w.failures = 0
    await w.desk.pair("test")
    let groups = try await w.desk.readGroups()
    let group = try #require(groups.first)
    await #expect(throws: ChatError.invalid) { try await w.desk.readTimeline(group) }
}

@MainActor @Test func panelPoll() async throws {
    let w = GroupWire()
    let d = w.desk
    w.failures = 0
    await d.pair("test")
    await d.pollGroups()
    let group = try #require(d.panel.groups.first)
    d.showGroup(.thread(group.id))
    await d.pollGroups()
    #expect(d.panel.messages.first?.delivery.first?.state == .queued)
    await d.pollGroups()
    #expect(d.panel.messages.first?.delivery.first?.state == .slow)
    w.bad = "seq"
    await d.pollGroups()
    #expect(d.panel.problem)
    #expect(d.panel.messages.count == 101)
    w.off = true
    await d.pollGroups()
    #expect(!d.panel.enabled)
    #expect(d.panel.selected == nil)
    #expect(d.panel.route == .thread("g"))
    #expect(d.panel.messages.isEmpty)
    w.off = false
    w.bad = ""
    w.leave = true
    await d.pollGroups()
    #expect(d.panel.route == nil)
    #expect(d.panel.messages.isEmpty)
}

@MainActor @Test func panelDraft() async throws {
    let w = GroupWire()
    let d = w.desk
    await d.pair("test")
    await d.pollGroups()
    d.showGroup(.create)
    let scope = d.pairing
    let create = GroupDraft(text: "Crew", people: ["a","b"])
    d.editGroup(create, at: .create, pairing: scope)
    d.showGroup(.thread("g"))
    #expect(d.panel.draft == GroupDraft())
    d.editGroup(GroupDraft(text: "late"), at: .create, pairing: scope)
    #expect(d.panel.draft == GroupDraft())
    let message = GroupDraft(text: "@Alex", people: [])
    d.editGroup(message, at: .thread("g"), pairing: scope)
    #expect(d.panel.draft == message)
    d.showGroup(.create)
    #expect(d.panel.draft == create)
    d.disconnect()
    #expect(d.panel.route == nil)
    #expect(d.panel.groups.isEmpty)
    await d.pair("test")
    await d.pollGroups()
    d.showGroup(.create)
    d.editGroup(create, at: .create, pairing: scope)
    #expect(d.panel.draft == GroupDraft())
    w.rotate = true
    await d.pollGroups()
    #expect(!d.panel.problem)
    #expect(d.panel.route == nil)
}

@MainActor @Test func priorPairingGroup() async throws {
    let wire = GroupWire()
    wire.prior = true
    await wire.desk.pair("test")
    await wire.desk.pollGroups()
    let group = try #require(wire.desk.panel.groups.first)
    #expect(group.name == "Crew")
    #expect(group.requestID == nil)
}

@MainActor @Test(arguments: [403,404]) func groupAccess(code: Int) async throws {
    let wire = GroupWire(), d = wire.desk
    await d.pair("test")
    d.showGroup(.thread("g"))
    await d.pollGroups()
    #expect(d.panel.loaded)
    wire.refusal = code
    await d.pollGroups()
    #expect(d.panel.messages.isEmpty)
    #expect(!d.panel.loaded)
    #expect(d.panel.selected == nil)
    #expect(d.panel.route == .thread("g"))
    #expect(d.panel.enabled == (code == 404))
}

@Test func groupLabels() throws {
    let record = GroupRecord(id: "g", name: "Crew", request_id: nil,
                             members: ["z","a","b"], names: ["z":"Alex","a":"alex","b":"You"], latest_id: nil)
    let group = try DeskGroup(record, pairing: UUID())
    #expect(group.label("z") == "Alex (2)")
    #expect(group.label("a") == "alex (1)")
    #expect(group.label("b") != group.label("human"))
}
