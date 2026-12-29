import Foundation
import Testing
@testable import DeskCore

@MainActor private final class Server {
    let sample: Sample
    let cookie = "desk=" + String(repeating: "0", count: 64)
    var calls = [URLRequest]()
    var loads = 0
    var snapshot: Data
    var inboxStatus = 200
    var status = 200
    var body: Data
    var wrongURL = false
    var during: (() async -> Void)?

    init() throws {
        sample = try Sample.load()
        let path = try #require(Bundle.module.url(forResource: "fixture-r1", withExtension: "json"))
        let fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [String: Any]
        snapshot = try JSONSerialization.data(withJSONObject: #require(fixture?["inbox"]))
        let q = sample.question
        body = try JSONEncoder().encode(["question_id": q.question_id, "body": q.body,
                                         "nonce": q.nonce, "token": q.token])
    }

    func connect() async -> DeskSession {
        let desk = DeskSession { [self] request in
            var data = Data()
            var code = 303
            var url = request.url!
            if url.path == "/api/v1/inbox" {
                loads += 1
                data = snapshot
                code = inboxStatus
            } else if url.path != "/pair" {
                calls.append(request)
                if let action = during {
                    during = nil
                    await action()
                }
                if status == 0 { throw URLError(.timedOut) }
                code = status
                data = body
                if wrongURL { url.appendPathComponent("wrong") }
            }
            return (data, HTTPURLResponse(url: url, statusCode: code, httpVersion: nil,
                                          headerFields: ["Set-Cookie": cookie])!)
        }
        await desk.pair("sample")
        return desk
    }
}

@MainActor @Test func identicalManualRetry() async throws {
    let server = try Server()
    let desk = await server.connect()
    let row = server.sample.inbox.needs_you[0]
    server.during = { await desk.open(row) }
    await desk.open(row)
    let editor = try #require(desk.editor)
    #expect(editor.question.body == server.sample.question.body)
    await desk.answer(editor, " ")
    await desk.retry(editor)
    await desk.open(row)
    #expect(server.calls.count == 1)
    server.status = 0
    server.during = {
        await desk.answer(editor, "duplicate")
        desk.close()
    }
    await desk.answer(editor, " Monday ")
    #expect(server.calls.count == 2)
    let bytes = try #require(server.calls.last?.httpBody)
    #expect(try JSONDecoder().decode([String:String].self, from: bytes) == server.sample.post)
    #expect(desk.result == .unconfirmed(bytes))
    await desk.answer(editor, "changed")
    await desk.refresh()
    #expect(server.loads == 1)
    #expect(desk.result == .unconfirmed(bytes))
    #expect(server.calls.count == 2)
    server.during = { await desk.retry(editor) }
    server.status = 503
    await desk.retry(editor)
    server.status = 200
    server.body = try JSONEncoder().encode(server.sample.receipt)
    server.wrongURL = true
    await desk.retry(editor)
    #expect(desk.result == .unconfirmed(bytes))
    server.wrongURL = false
    await desk.retry(editor)
    #expect(desk.result == .received(server.sample.receipt["event_id"]!))
    await desk.retry(editor)
    #expect(server.calls.count == 5)
    let origin = "http://127.0.0.1:8766"
    for (i, request) in server.calls.enumerated() {
        #expect(request.url?.absoluteString == origin + "/api/v1/q/alex/" + row.ref.id)
        #expect(request.value(forHTTPHeaderField: "Cookie") == server.cookie)
        #expect(request.httpMethod == (i == 0 ? "GET" : "POST"))
        if i > 0 {
            #expect(request.httpBody == bytes)
            #expect(request.value(forHTTPHeaderField: "Origin") == origin)
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        }
    }
    desk.close()
    #expect(desk.editor == nil && desk.result == nil)
}

@MainActor @Test func questionGuards() async throws {
    let server = try Server()
    let desk = await server.connect()
    let row = server.sample.inbox.needs_you[0]
    await desk.open(server.sample.inbox.worth_noticing[0])
    #expect(server.calls.isEmpty)
    await desk.open(server.sample.inbox.you_could[0]) // wrong question_id
    #expect(desk.editor == nil)
    server.wrongURL = true
    await desk.open(row)
    #expect(desk.editor == nil)
    server.wrongURL = false
    server.status = 409
    server.body = Data(#"{"error":"approval_required"}"#.utf8)
    await desk.open(row)
    #expect(desk.editor == nil)
    #expect(desk.message?.contains("Otherwise it won’t be done") == true)
    server.status = 401
    await desk.open(row)
    #expect(!desk.paired)
    await desk.open(row)
    #expect(server.calls.count == 4)
}

@MainActor @Test func settledRefusals() async throws {
    let server = try Server()
    let desk = await server.connect()
    let row = server.sample.inbox.needs_you[0]
    await desk.open(row)
    let old = try #require(desk.editor)
    desk.close()
    await desk.open(row)
    let current = try #require(desk.editor)
    await desk.answer(old, "no")
    #expect(server.calls.count == 2)
    server.status = 503
    await desk.answer(current, "yes")
    await desk.retry(old)
    #expect(server.calls.count == 3)
    server.status = 409
    server.body = Data(#"{"error":"conflict"}"#.utf8)
    await desk.retry(current)
    #expect(desk.message?.contains("different") == true)
    await desk.retry(current)
    #expect(server.calls.count == 4)
    desk.disconnect()
    #expect(desk.editor == nil && desk.result == nil)
}

@MainActor @Test func expiredPost() async throws {
    let server = try Server()
    let desk = await server.connect()
    await desk.open(server.sample.inbox.needs_you[0])
    let editor = try #require(desk.editor)
    server.status = 401
    await desk.answer(editor, "Monday")
    #expect(!desk.paired && desk.editor == nil && desk.inbox == nil)
    #expect(desk.message == "Your Desk session ended. Choose Connect to use Desk again.")
}

@Test func rejectUnsafeRoutes() throws {
    let row = try Sample.load().inbox.needs_you[0]
    for bad in ["", ".", "..", "../alex", "a/b", "%2f", "a?b", "a#b"] {
        for (home, id) in [(bad, row.ref.id), (row.home, bad)] {
            let item = Item(id: row.id, employee: row.employee, home: home, title: row.title,
                            timestamp: nil, ref: .init(kind: "question", id: id, project: nil),
                            waiting_for: nil, since: nil, wake_at: nil, on_whom: nil)
            #expect(!item.canAnswer)
        }
    }
}

@MainActor @Test func lookupFailureIsNotClosure() async throws {
    // Carrier state isn't a detail permission. Simulate an open question
    // still listed after GET returns the same opaque 404 as a closed one.
    let server = try cardFixture([("south", "ash")])
    let desk = await server.connect()
    let pin = try #require(desk.pins(for: "ash").first?.item)
    server.status = 404
    server.body = Data(#"{"error":"not_open"}"#.utf8)
    await desk.open(pin)
    #expect(server.loads == 2)
    #expect(desk.pins(for: "ash").first?.item == pin)
    #expect(desk.editor == nil)
    #expect(desk.message == "Question unavailable. Inbox refreshed.")
    #expect(Reply.refresh.description.contains("unavailable"))
}

@MainActor @Test func closedDuringReviewOrSend() async throws {
    for statusCode in [404, 409] {
        for duringSend in [false, true] {
            let server = try Server()
            let desk = await server.connect()
            let row = server.sample.inbox.needs_you[0]
            if duringSend { await desk.open(row) }
            server.status = statusCode
            server.body = try JSONEncoder().encode(server.sample.error)
            server.snapshot = Data(#"{"needs_you":[],"worth_noticing":[],"blockers":[],"you_could":[]}"#.utf8)
            if duringSend {
                let editor = try #require(desk.editor)
                await desk.answer(editor, "Monday")
                await desk.retry(editor)
            } else {
                await desk.open(row)
            }
            #expect(server.loads == 2)
            #expect(desk.editor == nil && desk.result == nil)
            #expect(desk.inbox?.needs_you.isEmpty == true)
            #expect(desk.message?.contains("Question unavailable") == true)
            await desk.open(row)
            #expect(server.calls.count == (duringSend ? 2 : 1))
        }
    }
}

@MainActor @Test func closedRefreshFailure() async throws {
    for code in [401, 503] {
        let server = try Server()
        let desk = await server.connect()
        server.status = 404
        server.inboxStatus = code
        await desk.open(server.sample.inbox.needs_you[0])
        #expect(desk.inbox == nil)
        #expect(desk.paired == (code != 401))
        #expect(desk.message?.contains(code == 401 ? "session ended" : "refresh") == true)
    }
}

@MainActor @Test func onlyCurrentUniqueTarget() async throws {
    for duplicate in [true, false] {
        let server = try Server()
        var snapshot = try #require(JSONSerialization.jsonObject(with: server.snapshot) as? [String: Any])
        var rows = try #require(snapshot["needs_you"] as? [[String: Any]])
        rows[0]["home"] = "sam"
        snapshot[duplicate ? "you_could" : "needs_you"] = rows
        server.snapshot = try JSONSerialization.data(withJSONObject: snapshot)
        let desk = await server.connect()
        await desk.open(server.sample.inbox.needs_you[0])
        #expect(server.calls.isEmpty)
        #expect(desk.editor == nil)
    }
}

@MainActor @Test func incompleteReview() async throws {
    for key in ["body", "nonce", "token"] {
        let server = try Server()
        var detail = try JSONDecoder().decode([String: String].self, from: server.body)
        detail[key] = "  "
        server.body = try JSONEncoder().encode(detail)
        let desk = await server.connect()
        await desk.open(server.sample.inbox.needs_you[0])
        #expect(desk.editor == nil)
    }
}

@Test func malformedAcceptance() throws {
    for id in [" ", "event-", "event-bad id", "question-abc"] {
        let data = try JSONEncoder().encode(["status": "accepted", "event_id": id])
        #expect(Reply(status: 200, body: data, submitted: Data()) == .unconfirmed(Data()))
    }
}

@MainActor @Test func pinPortThroughAnswer() async throws {
    let server = try Server()
    var calls = [URLRequest]()
    let desk = DeskSession { request in
        calls.append(request)
        let path = request.url!.path
        let data = path == "/api/v1/inbox" ? server.snapshot : server.body
        return (data, HTTPURLResponse(url: request.url!, statusCode: path == "/pair" ? 303 : 200,
            httpVersion: nil, headerFields: ["Set-Cookie": server.cookie])!)
    }
    await desk.pair("code", port: "9001")
    #expect(desk.placeholder == nil)
    await desk.pair("other", port: "9002")
    await desk.refresh()
    await desk.open(server.sample.inbox.needs_you[0])
    let editor = try #require(desk.editor)
    await desk.answer(editor, "yes")
    #expect(calls.count == 5)
    for call in calls {
        #expect(call.url?.host == "127.0.0.1")
        #expect(call.url?.port == 9001)
        if call.httpMethod == "POST" {
            #expect(call.value(forHTTPHeaderField: "Origin") == "http://127.0.0.1:9001")
        }
    }
}

@MainActor @Test func rejectMalformedLists() async throws {
    let server = try Server()
    let original = try #require(JSONSerialization.jsonObject(with: server.snapshot) as? [String: Any])
    let desk = await server.connect()
    for section in ["needs_you", "you_could", "worth_noticing", "blockers"] {
        var snapshot = original
        let source = try #require(original[section] as? [[String: Any]])
        for problem in ["kind", "empty", "duplicate"] {
            var rows = source
            switch problem {
            case "kind": rows[0]["ref"] = ["kind": "chat", "id": "other"]
            case "empty": rows[0]["id"] = ""
            default: rows.append(source[0])
            }
            snapshot[section] = rows
            server.snapshot = try JSONSerialization.data(withJSONObject: snapshot)
            await desk.refresh()
            #expect(desk.inbox == nil, "\(section) \(problem)")
            #expect(desk.message != nil)
        }
    }
}

@MainActor @Test func replaceAdminSnapshot() async throws {
    let server = try Server()
    let desk = await server.connect()
    let first = try #require(desk.inbox)
    #expect(first.worth_noticing.map(\.ref.kind) == ["work", "notice"])
    #expect(first.you_could.count == 1)
    server.inboxStatus = 503
    await desk.refresh()
    #expect(desk.inbox?.blockers == first.blockers)
    server.inboxStatus = 403
    await desk.refresh()
    #expect(desk.inbox == nil)
    server.inboxStatus = 200
    let path = try #require(Bundle.module.url(forResource: "blockers-v1", withExtension: "json"))
    var slice = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [String: Any])
    for key in ["needs_you", "you_could", "worth_noticing"] { slice[key] = [] as [String] }
    server.snapshot = try JSONSerialization.data(withJSONObject: slice)
    await desk.refresh()
    let next = try #require(desk.inbox)
    #expect(next.blockers == (try BlockerSnapshot.sample()).rows(.all))
    #expect(next.worth_noticing.isEmpty && next.you_could.isEmpty && next.needs_you.isEmpty)
}

@MainActor private func cardFixture(_ rows: [(String, String?)], suggestion: Bool = false) throws -> Server {
    let server = try Server()
    let id = server.sample.question.question_id
    let entries = rows.enumerated().map { index, pair -> [String: Any] in
        var row: [String: Any] = ["id":"row-\(index)", "employee":"Fern", "home":pair.0,
                                  "title":"Report date?", "ref":["kind":"question", "id":id]]
        row["employee_id"] = pair.1
        return row
    }
    server.snapshot = try JSONSerialization.data(withJSONObject: [
        "needs_you": suggestion ? [] : entries, "you_could": suggestion ? entries : [],
        "worth_noticing": [], "blockers": []
    ])
    return server
}

@MainActor @Test func explicitPinBinding() async throws {
    let server = try cardFixture([("fern",nil),("south","ash"),("east","ash"),("../bad","ash")])
    let desk = await server.connect()
    #expect(desk.pins(for: "fern").isEmpty)
    #expect(desk.pins(for: "ash").compactMap { $0.item?.home } == ["south","east"])
    let suggestions = try await cardFixture([("south","ash")], suggestion: true).connect()
    #expect(suggestions.pins(for: "ash").isEmpty)
    let duplicate = try await cardFixture([("south","ash"),("south","fern")]).connect()
    #expect(duplicate.pins(for: "ash").isEmpty)
    #expect(duplicate.pins(for: "fern").isEmpty)
}

@MainActor @Test func missingNotAnswered() async throws {
    let server = try cardFixture([("south","ash")])
    let desk = await server.connect()
    let first = try #require(desk.pins(for: "ash").first)
    server.status = 404
    server.snapshot = try cardFixture([]).snapshot
    await desk.open(try #require(first.item))
    let stale = try #require(desk.pins(for: "ash").first)
    #expect(stale.id == first.id)
    #expect(stale.item == nil)
    server.snapshot = try cardFixture([("south","ash")]).snapshot
    await desk.refresh()
    #expect(desk.pins(for: "ash").first?.item == first.item)
    server.inboxStatus = 401
    await desk.refresh()
    #expect(desk.pins(for: "ash").isEmpty)
}

@MainActor @Test func receiptRemovesOnlyMatchingPin() async throws {
    let server = try cardFixture([("south","ash"),("east","ash")])
    let desk = await server.connect()
    await desk.open(try #require(desk.inbox?.needs_you.first))
    let editor = try #require(desk.editor)
    server.body = try JSONEncoder().encode(server.sample.receipt)
    server.status = 503
    await desk.answer(editor, "Monday")
    #expect(desk.pins(for: "ash").count == 2)
    server.status = 200
    await desk.retry(editor)
    desk.close()
    await desk.refresh()
    #expect(desk.pins(for: "ash").compactMap { $0.item?.home } == ["east"])
    desk.disconnect()
    await desk.pair("again")
    #expect(desk.pins(for: "ash").count == 2)
}

@MainActor @Test func recoverAfterPostConflict() async throws {
    for reason in ["conflict","not_open","unknown"] {
        let server = try cardFixture([("south","ash")])
        let desk = await server.connect()
        await desk.open(try #require(desk.inbox?.needs_you.first))
        let editor = try #require(desk.editor)
        server.status = 503
        await desk.answer(editor, "Monday")
        server.status = 409
        server.body = try JSONEncoder().encode(["error":reason])
        server.snapshot = try cardFixture([]).snapshot
        await desk.retry(editor)
        #expect(server.loads == 2)
        #expect(desk.result == nil && desk.editor == nil)
        #expect(desk.recovery?.answer == "Monday")
        #expect(desk.recovery?.home == "south")
        await desk.retry(editor)
        #expect(server.calls.count == 3)
        desk.disconnect()
        #expect(desk.recovery == nil)
    }
}

@MainActor @Test func approvalSaysWhereToReply() async throws {
    let server = try cardFixture([("south","ash")])
    let desk = await server.connect()
    let row = try #require(desk.inbox?.needs_you.first)
    server.status = 409
    server.body = Data(#"{"error":"approval_required"}"#.utf8)
    await desk.open(row)
    #expect(desk.message == "This needs your approval, which Desk can’t give right now. The setup guide says how to turn approvals on. If this employee also messages you in another app, such as Telegram, reply there. Otherwise it won’t be done.")
    #expect(desk.editor == nil)
    desk.disconnect()
    #expect(desk.message != Reply.approvalRequired.description)
}

@MainActor @Test func independentPinRead() async throws {
    let server = try Server()
    let desk = await server.connect()
    server.snapshot = try cardFixture([("south","ash")]).snapshot
    await desk.pollPins()
    #expect(desk.inbox?.needs_you.first?.home == "south")
    #expect(server.calls.isEmpty)
    await desk.open(try #require(desk.inbox?.needs_you.first))
    await desk.pollPins()
    #expect(server.loads == 2)
    desk.close()
    server.inboxStatus = 401
    await desk.pollPins()
    #expect(!desk.paired)
}

@MainActor @Test func latePinsCannotReturn() async throws {
    let server = try Server()
    var desk: DeskSession!
    var observed = false
    desk = DeskSession { request in
        let pair = request.url!.path == "/pair"
        if request.url!.path == "/api/v1/inbox" {
            observed = !desk.busy
            desk.disconnect()
        }
        return (server.snapshot, HTTPURLResponse(url: request.url!, statusCode: pair ? 303 : 200,
            httpVersion: nil, headerFields: ["Set-Cookie":server.cookie])!)
    }
    await desk.openChat("sample", port: "8766")
    await desk.pollPins()
    #expect(observed && !desk.paired && desk.inbox == nil)
}

@MainActor @Test func onlyReviewInBoundChat() async throws {
    let server = try cardFixture([("south","ash"),("north","unknown")])
    let desk = DeskSession { request in
        let url = request.url!
        var data = Data()
        switch url.path {
        case "/pair": break
        case "/api/v1/inbox": data = server.snapshot
        case let path where path.hasPrefix("/api/v1/q/"):
            server.calls.append(request)
            data = server.body
        default:
            let page = try ChatSample.load().read(url.path)
            data = Data(String(decoding: page, as: UTF8.self)
                .replacingOccurrences(of: "Ash", with: "Fern")
                .replacingOccurrences(of: "configured", with: "unavailable").utf8)
        }
        return (data, HTTPURLResponse(url: url, statusCode: url.path == "/pair" ? 303 : 200,
            httpVersion: nil, headerFields: ["Set-Cookie":server.cookie])!)
    }
    await desk.pair("code")
    await desk.chatRead(.start)
    let row = try #require(desk.inbox?.needs_you.first)
    let alert = AlertFixture(employee: "ash", home: row.home, question: row.ref.id)
    #expect(desk.chat?.employee?.name == "Fern")
    await alert.review(desk)
    #expect(server.calls.isEmpty)
    desk.close()
    await desk.chatRead(.employee("ash"))
    #expect(desk.chat?.employee?.name == "Fern")
    #expect(desk.chat?.employee?.route == .unavailable && desk.chat?.timeline.isEmpty == true)
    await desk.openPin(try #require(desk.inbox?.needs_you.last))
    let snapshot = server.snapshot
    server.snapshot = try cardFixture([]).snapshot
    await desk.pollPins()
    await alert.review(desk)
    server.snapshot = snapshot
    await desk.pollPins()
    #expect(server.calls.isEmpty)
    desk.close()
    try markReadOnly(server, incomplete: false)
    await desk.pollPins()
    let pin = try #require(desk.pins(for: "ash").first?.item)
    #expect(pin.title == row.title && !pin.canAnswer)
    await alert.review(desk)
    #expect(server.calls.isEmpty && desk.editor == nil)
    desk.close()
    server.snapshot = snapshot
    await desk.pollPins()
    await alert.review(desk)
    #expect(server.calls.count == 1 && desk.editor != nil)
    await desk.chatRead(.employee("fern"))
    #expect(desk.chat?.employee?.id == "ash")
}

// Test-only alert center: persist an opaque target through a poll, but
// re-resolve the binding at action time. No OS permission or saved content.
@MainActor private struct AlertFixture {
    let employee: String
    let home: String
    let question: String

    func review(_ desk: DeskSession) async {
        if let row = desk.pins(for: employee).compactMap({ $0.item }).first(where: {
            $0.home == home && $0.ref.id == question
        }) {
            await desk.openPin(row)
        }
    }
}

@MainActor @Test func foregroundRefreshWinsOverLatePoll() async throws {
    let old = try Server(), fresh = try cardFixture([("south","ash")])
    var desk: DeskSession!
    desk = DeskSession { request in
        let pair = request.url!.path == "/pair"
        var data = fresh.snapshot
        if request.url!.path == "/api/v1/inbox" && !desk.busy {
            old.loads += 1
            data = old.snapshot
            await desk.refresh()
        }
        return (data, HTTPURLResponse(url: request.url!, statusCode: pair ? 303 : 200,
            httpVersion: nil, headerFields: ["Set-Cookie":old.cookie])!)
    }
    await desk.openChat("sample", port: "8766")
    await desk.pollPins()
    #expect(old.loads == 1)
    #expect(desk.inbox?.needs_you.first?.home == "south")
}

@MainActor private func markReadOnly(_ server: Server, incomplete: Bool) throws {
    var feed = try #require(JSONSerialization.jsonObject(with: server.snapshot) as? [String: Any])
    feed["questions_incomplete"] = incomplete
    server.snapshot = try JSONSerialization.data(withJSONObject: feed)
}

@MainActor @Test(arguments: [false, true], [false, true])
func readOnlyAdmin(_ incomplete: Bool, _ suggestion: Bool) async throws {
    let server = try cardFixture([("south","ash")], suggestion: suggestion)
    let desk = await server.connect()
    let legacy = try #require(suggestion ? desk.inbox?.you_could.first : desk.inbox?.needs_you.first)
    #expect(legacy.canAnswer)
    try markReadOnly(server, incomplete: incomplete)
    await desk.refresh()
    let row = try #require(suggestion ? desk.inbox?.you_could.first : desk.inbox?.needs_you.first)
    #expect(!row.canAnswer)
    await desk.open(legacy)
    #expect(server.calls.isEmpty)
    desk.close()
    await desk.open(row)
    #expect(server.calls.isEmpty && desk.editor == nil)
}

@MainActor @Test(arguments: ["readonly", "denied", "invalid", "changed", "duplicate", "outage"])
func approvalSnapshot(_ change: String) async throws {
    let server = try cardFixture([("south","ash")])
    let desk = await server.connect()
    let original = server.snapshot
    let row = try #require(desk.inbox?.needs_you.first)
    server.status = 409
    server.body = Data(#"{"error":"approval_required"}"#.utf8)
    await desk.open(row)
    await desk.pollPins()
    #expect(desk.message?.contains("Otherwise it won’t be done") == true)

    switch change {
    case "readonly": try markReadOnly(server, incomplete: false)
    case "denied": server.inboxStatus = 403
    case "invalid": server.snapshot = Data()
    case "changed": server.snapshot = try cardFixture([("south","oak")]).snapshot
    case "duplicate":
        let data = try cardFixture([("south","ash"), ("south","ash")]).snapshot
        server.snapshot = Data(String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "row-1", with: "row-0").utf8)
    default: server.inboxStatus = 503
    }
    await desk.pollPins()
    #expect(desk.message == nil)
    server.snapshot = original
    server.inboxStatus = 200
    await desk.pollPins()
    #expect(desk.message == nil)
    #expect(server.calls.count == 1)
}

@MainActor @Test func reviewerApproval() async throws {
    let server = try cardFixture([("south","ash")])
    let desk = await server.connect()
    let row = try #require(desk.inbox?.needs_you.first)
    server.status = 409
    server.body = Data(#"{"error":"approval_required"}"#.utf8)
    await desk.open(row)
    #expect(desk.message == Reply.approvalRequired.description)
    try markReadOnly(server, incomplete: false)
    await desk.pollPins()
    #expect(desk.inbox?.needs_you.first?.readOnly == true)
    #expect(desk.message == nil)
}
