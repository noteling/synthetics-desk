import Testing
import Foundation
@testable import DeskCore

@MainActor private final class WriteWire {
    var code = 200
    var rotate = ""
    var auth = "n"
    var response = #"{"id":"result","receipt":"accepted"}"#
    var paths = [String]()
    var bodies = [[String: Any]]()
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
        if url.path == "/api/v1/chat/groups" {
            return reply(200, #"{"path":"/api/v1/chat/groups","rows":[{"id":"crew","name":"Crew","members":["a","b"],"names":{},"request_id":"12345678-1234-1234-1234-123456789012"}]}"#)
        }
        if url.path.hasSuffix("/timeline") {
            let key = bodies.last?["request_id"] as? String ?? ""
            return reply(200, """
            {"path":"\(url.path)","rows":[{"id":"result","seq":1,"author":"human","time":"now","text":"test","mentions":[],
            "request_id":"\(key.lowercased())","delivery":[{"employee":"a","state":"queued"},{"employee":"b","state":"queued"}]}]}
            """)
        }
        paths.append(url.path)
        if rotate == request.httpMethod {
            desk.disconnect()
            await desk.pair("new")
        }
        if request.httpMethod == "GET" { return reply(200, #"{"nonce":"\#(auth)","token":"t"}"#) }
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Origin") == "http://127.0.0.1:8766")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String:Any]
        #expect(body["nonce"] as? String == auth)
        #expect(body["token"] as? String == "t")
        bodies.append(body)
        return reply(code, response)
    }

    func crew(_ id: String = "crew", request: UUID = UUID()) throws -> DeskGroup {
        try DeskGroup(GroupRecord(id: id, name: "Crew", request_id: request, members: ["a","b"],
                                  names: [:], latest_id: nil), pairing: desk.pairing)
    }
}

@MainActor @Test func writeCreate() async throws {
    let w = WriteWire()
    await w.desk.pair("test")
    let scope = w.desk.pairing
    for name in [" ", "x\0", String(repeating: "é", count: 41)] {
        await w.desk.createGroup(name, members: ["a","b"], pairing: scope)
    }
    for ids in [["a"],["a","a"],["a","human"],["a","/"]] {
        await w.desk.createGroup("Crew", members: ids, pairing: scope)
    }
    #expect(w.paths.isEmpty)
    w.code = 500
    await w.desk.createGroup("Crew", members: ["a","b"], pairing: scope)
    let pending = try #require(w.desk.groupWrite)
    #expect(pending.state == .unconfirmed)
    #expect(w.paths == Array(repeating: "/api/v1/chat/groups/create", count: 2))
    let body = try #require(w.bodies.first)
    #expect(body.count == 5)
    #expect(body["name"] as? String == "Crew")
    #expect(body["members"] as? [String] == ["a","b"])
    #expect(body["request_id"] as? String == pending.id.uuidString)
    w.desk.reconcile(groups: [try w.crew()])
    #expect(w.desk.groupWrite?.state == .unconfirmed)
    w.desk.reconcile(groups: [try w.crew(request: pending.id)])
    #expect(w.desk.groupWrite?.state == .accepted("crew"))
}

@MainActor @Test func writeSend() async throws {
    let w = WriteWire()
    await w.desk.pair("test")
    let group = try w.crew()
    for ids in [["x"],["a","a"]] { await w.desk.sendGroup(group, text: "Hi", mentions: ids) }
    await w.desk.sendGroup(group, text: " ", mentions: [])
    #expect(w.paths.isEmpty)
    w.response = #"{"receipt":"queued","id":"r"}"#
    await w.desk.sendGroup(group, text: "@b", mentions: ["a"])
    let pending = try #require(w.desk.groupWrite)
    #expect(pending.state == .unconfirmed)
    await w.desk.sendGroup(group, text: "other", mentions: [])
    #expect(w.paths == Array(repeating: "/api/v1/chat/groups/crew/send", count: 2))
    w.code = 409
    w.auth = "fresh"
    await w.desk.retryGroup(pending.id)
    #expect(w.desk.groupWrite?.state == .unconfirmed)
    #expect(w.bodies.count == 2)
    for body in w.bodies {
        #expect(body.count == 5)
        #expect(body["mentions"] as? [String] == ["a"])
        #expect(body["text"] as? String == "@b")
        #expect(body["request_id"] as? String == pending.id.uuidString)
    }
    func row(_ author: String) -> GroupMessage {
        GroupMessage(id: "r", time: "", author: author, text: "@b", seq: 1, parent: nil,
                     mentions: ["a"], request_id: pending.id, delivery: [])
    }
    w.desk.reconcile(group: try w.crew("other"), rows: [row("human")])
    w.desk.reconcile(group: group, rows: [row("a")])
    #expect(w.desk.groupWrite?.state == .unconfirmed)
    w.desk.reconcile(group: group, rows: [row("human")])
    #expect(w.desk.groupWrite?.state == .accepted("r"))
}

@MainActor @Test(arguments: ["GET","POST"]) func writeRotate(stage: String) async throws {
    let w = WriteWire()
    await w.desk.pair("test")
    let scope = w.desk.pairing
    let group = try w.crew()
    w.rotate = stage
    await w.desk.sendGroup(group, text: "test", mentions: [])
    await w.desk.sendGroup(group, text: "old", mentions: [])
    await w.desk.createGroup("Crew", members: ["a","b"], pairing: scope)
    #expect(w.desk.groupWrite == nil)
    #expect(w.paths.count == (stage == "GET" ? 1 : 2))
}

@MainActor @Test func writeReceipt() async throws {
    let w = WriteWire()
    await w.desk.pair("test")
    let group = try w.crew()
    w.auth = ""
    await w.desk.sendGroup(group, text: "one", mentions: [])
    #expect(w.bodies.isEmpty)
    let id = try #require(w.desk.groupWrite?.id)
    #expect(w.desk.groupWrite?.state == .notSent)
    w.auth = "n"
    await w.desk.retryGroup(id)
    #expect(w.desk.groupWrite?.state == .accepted("result"))
    w.desk.dismissGroupWrite(id)
    w.code = 400
    await w.desk.sendGroup(group, text: "two", mentions: [])
    #expect(w.desk.groupWrite?.state == .rejected)
    w.desk.dismissGroupWrite(try #require(w.desk.groupWrite?.id))
    w.code = 401
    await w.desk.sendGroup(group, text: "three", mentions: [])
    #expect(!w.desk.paired)
    #expect(w.desk.groupWrite == nil)
}

@MainActor @Test func draftSubmit() async throws {
    let w = WriteWire()
    let d = w.desk
    await d.pair("test")
    let scope = d.pairing
    let draft = GroupDraft(text: "Crew", people: ["b","a"])
    d.showGroup(.create)
    d.editGroup(draft, at: .create, pairing: scope)
    await d.submitDraft(draft, at: .create, pairing: scope)
    await d.pollGroups()
    await d.submitDraft(draft, at: .create, pairing: UUID())
    await d.submitDraft(GroupDraft(text: "Other", people: draft.people), at: .create, pairing: scope)
    d.showGroup(.thread("crew"))
    d.editGroup(draft, at: .thread("crew"), pairing: scope)
    await d.submitDraft(draft, at: .create, pairing: scope)
    await d.submitDraft(draft, at: .thread("crew"), pairing: UUID())
    #expect(w.bodies.isEmpty)
    w.code = 500
    await d.submitDraft(draft, at: .thread("crew"), pairing: scope)
    #expect(w.bodies.first?["mentions"] as? [String] == ["a","b"])
    #expect(d.panel.draft == draft)
    let pending = try #require(d.groupWrite)
    w.code = 200
    d.showGroup(.create)
    await d.retryGroup(pending.id)
    #expect(d.panel.draft == draft)
    d.dismissGroupWrite(pending.id)
    d.showGroup(.thread("crew"))
    #expect(d.panel.draft == GroupDraft())
    d.showGroup(.create)
    w.code = 500
    await d.submitDraft(draft, at: .create, pairing: scope)
    #expect(w.bodies.last?["members"] as? [String] == ["a","b"])
    let create = try #require(d.groupWrite)
    let changed = GroupDraft(text: "Next", people: draft.people)
    d.editGroup(changed, at: .create, pairing: scope)
    d.reconcile(groups: [try w.crew(request: create.id)])
    #expect(d.panel.draft == changed)
    d.dismissGroupWrite(create.id)
    await d.submitDraft(changed, at: .create, pairing: scope)
    let last = try #require(d.groupWrite)
    d.reconcile(groups: [try w.crew(request: last.id)])
    #expect(d.panel.draft == GroupDraft())
}

@MainActor @Test(arguments: [200,500]) func unlockNextMessage(code: Int) async throws {
    let w = WriteWire()
    w.code = code
    let d = w.desk
    await d.pair("test")
    await d.sendGroup(try w.crew(), text: "test", mentions: [])
    await d.pollGroups()
    #expect(d.groupWrite != nil)
    d.showGroup(.thread("crew"))
    await d.pollGroups()
    #expect(d.panel.messages.first?.text == "test")
    #expect(d.groupWrite == nil)
}
