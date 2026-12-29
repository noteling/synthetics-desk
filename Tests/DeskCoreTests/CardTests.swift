import Foundation
import Testing
@testable import DeskCore

@MainActor private final class Cards {
    let id = "question-" + String(repeating: "1", count: 32)
    var title = "Renew it", flags = #""answer":true,"approval":false,"do":true"#
    var open = true, state = "ok"
    /// What each POST gets: a status, or nil for a lost connection.
    var answers = [Int?]()
    var saves = [[String: Any]]()
    var authStatus = 200, timelineStatus = 200
    /// Both people's messages, newest first, as (id, time).
    var messages = [(String, String)]()
    /// The service's own row for an answer, newest of all. A service from before it sends none.
    var stored: String?
    var older = false
    lazy var desk = DeskSession { [weak self] in
        guard let self else { throw CancellationError() }
        return try self.handle($0)
    }

    private func handle(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        let path = request.url!.path
        func reply(_ code: Int, _ body: String) -> (Data, HTTPURLResponse) {
            (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil,
                headerFields: ["Set-Cookie": "desk=" + String(repeating: "a", count: 64)])!)
        }
        if path == "/pair" { return reply(303, "") }
        if path.hasSuffix("/employees") {
            return reply(200, #"{"path":"\#(path)","rows":[{"id":"cedar","name":"Cedar","route":"configured"},{"id":"fern","name":"Fern","route":"configured"}]}"#)
        }
        if path.hasSuffix("/timeline") {
            let rows = [stored].compactMap { $0 } + messages.map { id, time in
                #"{"id":"\#(id)","time":"\#(time)","text":"Hi","channel":"Desk","direction":"employee","kind":"message","receipt":"unavailable"}"#
            }
            let cursor = older ? "\"next\"" : "null", all = rows.joined(separator: ",")
            return reply(timelineStatus, #"{"path":"\#(path)","older":\#(cursor),"rows":[\#(all)]}"#)
        }
        if path == "/api/v1/inbox" {
            let row = """
            {"id":"r","employee":"Cedar","employee_id":"cedar","home":"cedar","title":"\(title)","body":"[do] \(title)",\(flags),
             "ref":{"kind":"question","id":"\(id)"}}
            """
            return reply(200, """
            {"needs_you":[\(open ? row : "")],"worth_noticing":[],"blockers":[],"you_could":[],"questions_incomplete":false,
             "team":[{"employee_id":"cedar","employee":"Cedar","state":"waiting","questions_state":"\(state)"}]}
            """)
        }
        #expect(path == "/api/v1/chat/cedar/answer")
        guard request.httpMethod == "POST" else { return reply(authStatus, #"{"nonce":"n","token":"t"}"#) }
        saves.append(try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any])
        guard let code = answers.isEmpty ? 200 : answers.removeFirst() else { throw URLError(.networkConnectionLost) }
        if code == 200 { open = false }
        return reply(code, code == 200 ? #"{"question":"\#(id)","receipt":"answered"}"# : "{}")
    }

    func card() async throws -> QuestionPin {
        await desk.openChat("code", port: "9898")
        await desk.pollPins()
        return try #require(desk.pins(for: "cedar").first)
    }
}

@MainActor @Test func doneClosesTheCardAndSaysSo() async throws {
    let cards = Cards(), desk = cards.desk
    let pin = try await cards.card()
    #expect(!desk.canSendReply(pin, done: false)) // an empty reply says nothing; an empty note is fine
    await desk.sendReply(pin, done: true)
    let body = try #require(cards.saves.first)
    #expect(cards.saves.count == 1 && body.count == 6)
    #expect(body["done"] as? Bool == true && body["text"] as? String == "")
    #expect(body["question"] as? String == cards.id)
    #expect(desk.pins(for: "cedar").isEmpty)
    #expect(desk.notice(for: "cedar")?.text("Cedar") == "Sent to Cedar")
}

@MainActor @Test func aLostConnectionIsCheckedBeforeAnythingIsSaid() async throws {
    let cards = Cards(), desk = cards.desk
    let pin = try await cards.card()
    desk.editReply("Friday", for: pin)
    cards.answers = [nil, 200]
    await desk.sendReply(pin, done: false)
    #expect(cards.saves.count == 2)
    #expect(cards.saves[0]["request_id"] as? String == cards.saves[1]["request_id"] as? String)
    #expect(cards.saves.allSatisfy { $0["text"] as? String == "Friday" && $0["done"] as? Bool == false })
    #expect(desk.pins(for: "cedar").isEmpty)
}

@MainActor @Test func anUncertainAnswerCanOnlyBeRepeated() async throws {
    let cards = Cards(), desk = cards.desk
    let pin = try await cards.card()
    desk.editReply("Friday", for: pin)
    cards.answers = [nil, 503]
    await desk.sendReply(pin, done: false)
    #expect(desk.reply(to: pin)?.state == .unconfirmed)
    desk.editReply("Monday", for: pin)
    #expect(desk.replyDraft(for: pin) == "Friday" && !desk.canSendReply(pin, done: true))
    cards.answers = [403]
    await desk.retryReply(pin)
    #expect(desk.reply(to: pin)?.state == .unconfirmed) // a later refusal says nothing about the first try
    await desk.retryReply(pin)
    #expect(Set(cards.saves.compactMap { $0["request_id"] as? String }).count == 1)
    #expect(desk.pins(for: "cedar").isEmpty)
}

@MainActor @Test func aRefusedAnswerKeepsItsText() async throws {
    let cards = Cards(), desk = cards.desk
    let pin = try await cards.card()
    desk.editReply("Friday", for: pin)
    for (auth, posts) in [(503, 0), (403, 0), (200, 1)] {
        cards.authStatus = auth
        cards.answers = [403]
        await desk.sendReply(pin, done: false)
        #expect(cards.saves.count == posts)
        #expect(desk.reply(to: pin)?.problem?.hasPrefix("Not sent.") == true)
        #expect(desk.replyDraft(for: pin) == "Friday" && desk.canSendReply(pin, done: false))
    }
}

@MainActor @Test(arguments: [true, false])
func aRequestClosedElsewhereKeepsWhatHeWrote(whileSending: Bool) async throws {
    let cards = Cards(), desk = cards.desk
    let pin = try await cards.card()
    desk.editReply("Friday", for: pin)
    if whileSending {
        cards.answers = [410]
        await desk.sendReply(pin, done: false)
        #expect(desk.notice(for: "cedar")?.sent == false)
    } else {
        cards.open = false
        await desk.pollPins()
    }
    #expect(desk.pins(for: "cedar").isEmpty)
    #expect(desk.recovery?.answer == "Friday" && desk.recovery?.home == "Cedar")
    #expect(desk.recovery?.title == "Draft for Cedar · Copy before dismissing")
}

@MainActor @Test func anUncertainAnswerWhoseCardGoesIsNotCalledADraft() async throws {
    let cards = Cards(), desk = cards.desk
    let pin = try await cards.card()
    desk.editReply("Friday", for: pin)
    cards.answers = [nil, nil]
    await desk.sendReply(pin, done: false)
    #expect(desk.reply(to: pin)?.state == .unconfirmed)
    cards.open = false // it was saved after all
    await desk.pollPins()
    #expect(desk.pins(for: "cedar").isEmpty && desk.recovery?.answer == "Friday")
    #expect(desk.recovery?.title.contains("may already have been sent") == true)
}

@MainActor @Test func aFailedReadIsNotAClosedRequest() async throws {
    let cards = Cards(), desk = cards.desk
    let pin = try await cards.card()
    desk.editReply("Friday", for: pin)
    cards.open = false
    cards.state = "error"
    await desk.pollPins()
    #expect(desk.pins(for: "cedar").map { $0.item == nil } == [true])
    #expect(desk.replyDraft(for: pin) == "Friday" && desk.recovery == nil)
}

@MainActor @Test func theServiceDecidesWhatACardOffers() async throws {
    for (flags, reply, done, approval) in [
        (#""answer":true,"approval":false,"do":false"#, true, false, false),
        (#""answer":false,"approval":true,"do":false"#, false, false, true),
        (#""answer":true,"approval":true,"do":true"#, false, false, true),
        (#""answer":false,"approval":false,"do":true"#, false, false, false),
        (#""since":null"#, false, false, false) // a service that knows nothing of this
    ] {
        let cards = Cards(), desk = cards.desk
        cards.flags = flags
        let pin = try await cards.card(), item = try #require(pin.item)
        #expect(item.canReply == reply && item.asksToDo == done && item.needsApproval == approval)
        desk.editReply("Yes", for: pin)
        #expect(desk.canSendReply(pin, done: false) == reply && desk.canSendReply(pin, done: true) == done)
    }
}

private let past = "2020-01-01T00:00:00Z", future = "2100-01-01T00:00:00.123456Z"

@MainActor private func shown(_ desk: DeskSession) throws -> [ChatMessage] {
    desk.transcript(of: try #require(desk.chat))
}

@MainActor @Test func anAnswerStaysInTheChatWhereItWasGiven() async throws {
    let cards = Cards(), desk = cards.desk
    cards.messages = [("a", past)]
    let pin = try await cards.card()
    desk.editReply("Friday", for: pin)
    #expect(try shown(desk).map(\.id) == ["a"]) // a draft is not an answer
    await desk.sendReply(pin, done: false)
    let answer = try #require(try shown(desk).last)
    #expect(answer.text == "Friday" && answer.direction == .human && answer.answered?.line == "Answer to: Renew it")
    // A later message goes below it, and reading the chat again doesn't take it away.
    cards.messages = [("b", future), ("a", past)]
    await desk.pollChat()
    #expect(try shown(desk).map(\.id) == ["a", answer.id, "b"])
    // It belongs to this person only, and is still there on coming back.
    await desk.chatRead(.employee("fern"))
    #expect(try shown(desk).map(\.id) == ["a", "b"])
    await desk.chatRead(.employee("cedar"))
    #expect(try shown(desk).map(\.id) == ["a", answer.id, "b"])
}

@MainActor @Test(arguments: ["", "Used the new card"])
func doneStaysInTheChatToo(note: String) async throws {
    let cards = Cards(), desk = cards.desk
    let pin = try await cards.card()
    desk.editReply(note, for: pin)
    await desk.sendReply(pin, done: true)
    let rows = try shown(desk)
    #expect(rows.map(\.text) == [note] && rows.first?.answered?.line == "Marked done: Renew it")
}

/// As the service writes it (tests/test_enrolled_http.py there).
private func storedAnswer(_ request: String, text: String, done: Bool) -> String {
    #"{"id":"s","time":"\#(future)","text":"\#(text)","channel":"Desk","direction":"human","kind":"message","receipt":"accepted","parent":null,"request_id":"\#(request)","answered":{"title":"Renew it","done":\#(done)}}"#
}

@MainActor @Test(arguments: [false, true])
func theServicesRowTakesOverFromTheAppsCopy(done: Bool) async throws {
    let cards = Cards(), desk = cards.desk
    cards.messages = [("a", past)]
    let pin = try await cards.card()
    if !done { desk.editReply("Friday", for: pin) }
    await desk.sendReply(pin, done: done)
    let copy = try #require(try shown(desk).last)
    let request = try #require(cards.saves.first?["request_id"] as? String)
    cards.stored = storedAnswer(request.lowercased(), text: done ? "Done" : "Friday", done: done)
    await desk.pollChat()
    let rows = try shown(desk)
    #expect(rows.map(\.id) == ["a", "s"]) // once, not twice
    #expect(rows.last?.answered == copy.answered && rows.last?.words == copy.words)
    #expect(copy.words == (done ? "" : "Friday"))
    // Another answer's row says nothing about this one.
    cards.stored = storedAnswer(UUID().uuidString, text: "Monday", done: false)
    await desk.pollChat()
    #expect(try shown(desk).map(\.id) == ["a", copy.id, "s"])
}

@MainActor @Test func aNewDeskShowsAnswersFromBeforeItOpened() async throws {
    let cards = Cards(), desk = cards.desk
    cards.messages = [("a", past)]
    cards.stored = storedAnswer(UUID().uuidString, text: "Friday", done: false)
    _ = try await cards.card()
    let answer = try #require(try shown(desk).last)
    #expect(answer.id == "s" && answer.words == "Friday" && answer.answered?.line == "Answer to: Renew it")
}

@MainActor @Test func onlyASavedAnswerIsShownAndOnlyOnce() async throws {
    for answers in [[403], [410], [nil, nil]] as [[Int?]] {
        let cards = Cards(), desk = cards.desk
        let pin = try await cards.card()
        desk.editReply("Friday", for: pin)
        cards.answers = answers
        await desk.sendReply(pin, done: false)
        #expect(try shown(desk).isEmpty, "\(answers)")
        guard answers.count == 2 else { continue }
        await desk.retryReply(pin)
        #expect(cards.saves.count == 3)
        #expect(try shown(desk).map(\.text) == ["Friday"])
    }
}

@MainActor @Test func anAnswerOlderThanTheLoadedPageWaitsForItsOwn() async throws {
    let cards = Cards(), desk = cards.desk
    let pin = try await cards.card()
    desk.editReply("Friday", for: pin)
    await desk.sendReply(pin, done: false)
    cards.messages = [("b", future)]
    cards.older = true
    await desk.pollChat()
    #expect(try shown(desk).map(\.id) == ["b"]) // at the top it would look like the start of the chat
    cards.older = false
    await desk.chatRead(.start)
    #expect(try shown(desk).map(\.text) == ["Friday", "Hi"])
}

/// 401: the connection ended. 403: chat was turned off. Neither may leave anything behind.
@MainActor @Test(arguments: [401, 403])
func answersGoWithAccess(status: Int) async throws {
    let cards = Cards(), desk = cards.desk
    let pin = try await cards.card()
    desk.editReply("Friday", for: pin)
    await desk.sendReply(pin, done: false)
    try #require(try shown(desk).count == 1)
    cards.timelineStatus = status
    await desk.pollChat()
    #expect(desk.chat == nil)
    cards.timelineStatus = 200
    if status == 401 { await desk.openChat("code", port: "9898") } else { await desk.chatRead(.start) }
    #expect(try shown(desk).isEmpty)
}
