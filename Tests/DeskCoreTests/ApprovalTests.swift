import Foundation
import Testing
@testable import DeskCore

@MainActor private final class Approving {
    let id = "question-" + String(repeating: "1", count: 32)
    var request: String? = #"{"id":"r1","action":"press the button “Sign in” on example.com","answer_by":"2030-01-01T00:00:00Z"}"#
    var open = true
    var plan: (Int, String)? = (200, #"{"request":"r1","prompt":"let Cedar press it","nonce":"n","token":"t"}"#)
    /// What each POST gets, or nil for a lost connection.
    var answers = [(Int, String)?]()
    var posts = [[String: String]](), reads = 0
    var prompts = [String](), owner = OwnerCheck.confirmed
    /// Runs while the Touch ID prompt is up.
    var meanwhile: (@MainActor () async -> Void)?
    lazy var desk = DeskSession(ownerCheck: { [weak self] prompt in
        guard let self else { return .unavailable }
        self.prompts.append(prompt)
        await self.meanwhile?()
        return self.owner
    }) { [weak self] in
        guard let self else { throw CancellationError() }
        return try self.handle($0)
    }

    func handle(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        let path = request.url!.path
        func reply(_ code: Int, _ body: String) -> (Data, HTTPURLResponse) {
            (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil,
                headerFields: ["Set-Cookie": "desk=" + String(repeating: "a", count: 64)])!)
        }
        if path == "/pair" { return reply(303, "") }
        if path == "/api/v1/disconnect" { return reply(200, "{}") }
        if path.hasSuffix("/employees") {
            return reply(200, #"{"path":"\#(path)","rows":[{"id":"cedar","name":"Cedar","route":"configured"}]}"#)
        }
        if path.hasSuffix("/timeline") { return reply(200, #"{"path":"\#(path)","rows":[]}"#) }
        if path == "/api/v1/inbox" {
            func row(_ id: String, _ ref: String) -> String {
                """
                {"id":"\(id)","employee":"Cedar","employee_id":"cedar","home":"cedar","title":"Cedar asks to press…","body":"Cedar asks to press “Sign in”, once.\\nWhy: To read it",
                 "answer":false,"approval":true,"do":false\(self.request.map { ",\"request\":" + $0 } ?? ""),
                 "ref":{"kind":"question","id":"\(ref)"}}
                """
            }
            let other = row("s", "question-" + String(repeating: "2", count: 32))
            return reply(200, """
            {"needs_you":[\((open ? [row("r", id)] : []).joined())\(open ? "," : "")\(other)],"worth_noticing":[],"blockers":[],
             "you_could":[],"questions_incomplete":false,
             "team":[{"employee_id":"cedar","employee":"Cedar","state":"waiting","questions_state":"ok"}]}
            """)
        }
        #expect(path == "/api/v1/approval/cedar/" + id)
        guard request.httpMethod == "POST" else {
            reads += 1
            guard let plan else { throw URLError(.cannotConnectToHost) }
            return reply(plan.0, plan.1)
        }
        #expect(request.value(forHTTPHeaderField: "Origin") == "http://127.0.0.1:9898")
        posts.append(try JSONDecoder().decode([String: String].self, from: request.httpBody!))
        guard !answers.isEmpty else {
            Issue.record("sent something nobody expected")
            throw URLError(.networkConnectionLost)
        }
        guard let answer = answers.removeFirst() else { throw URLError(.networkConnectionLost) }
        if answer.0 == 200 { open = false }
        return reply(answer.0, answer.1)
    }

    func card() async throws -> QuestionPin {
        await desk.openChat("code", port: "9898")
        await desk.pollPins()
        return try #require(desk.pins(for: "cedar").first { $0.id.question == id })
    }
}

private let approved = (200, #"{"receipt":"approved","text":"Approved. Cedar can do this once."}"#)
private let declined = (200, #"{"receipt":"declined","text":"Declined."}"#)
private let expired = (409, #"{"error":"changed","message":"This request has expired."}"#)

@MainActor @Test func approveAsksForTheOwnerAndSendsWhatWasShown() async throws {
    let service = Approving(), desk = service.desk
    let pin = try await service.card()
    #expect(pin.item?.canApprove == true && pin.item?.canReply == false)
    // The whole request, once.
    #expect(pin.item?.heading == "Cedar asks to press “Sign in”, once." && pin.item?.details == "Why: To read it")
    service.answers = [approved]
    service.meanwhile = { #expect(service.posts.isEmpty && desk.approvalStep(for: pin) == .checking) }
    await desk.decide(pin, approve: true)
    #expect(service.prompts == ["let Cedar press it"])
    #expect(service.posts == [["nonce": "n", "token": "t", "request": "r1", "decision": "approve"]])
    #expect(!desk.pins(for: "cedar").contains { $0.id == pin.id })
    let notice = try #require(desk.notice(for: "cedar"))
    #expect(notice.sent && notice.text("Cedar") == "Approved. Cedar can do this once.")
}

@MainActor @Test(arguments: [OwnerCheck.cancelled, .unavailable])
func withoutTheOwnerNothingIsSent(_ answer: OwnerCheck) async throws {
    let service = Approving(), desk = service.desk
    let pin = try await service.card()
    service.owner = answer
    await desk.decide(pin, approve: true)
    #expect(service.prompts.count == 1 && service.posts.isEmpty)
    if answer == .cancelled {
        #expect(desk.approvalStep(for: pin) == nil)
    } else {
        guard case .failed(let reason)? = desk.approvalStep(for: pin) else { Issue.record("no reason"); return }
        #expect(reason.hasPrefix("Nothing was approved."))
    }
    #expect(desk.canDecide(pin)) // and he can try again
}

@MainActor @Test func noOwnerCheckMeansNoApproval() async throws {
    let service = Approving()
    let plain = DeskSession { try service.handle($0) }
    await plain.openChat("code", port: "9898")
    await plain.pollPins()
    let pin = try #require(plain.pins(for: "cedar").first { $0.id.question == service.id })
    await plain.decide(pin, approve: true)
    #expect(service.reads == 1 && service.posts.isEmpty)
}

@MainActor @Test func declineNeedsNoFinger() async throws {
    let service = Approving(), desk = service.desk
    let pin = try await service.card()
    service.answers = [declined]
    await desk.decide(pin, approve: false)
    #expect(service.prompts.isEmpty && service.posts.first?["decision"] == "decline")
    #expect(desk.notice(for: "cedar")?.sent == false && desk.notice(for: "cedar")?.text("Cedar") == "Declined.")
}

@MainActor @Test func aRequestThatChangedIsNotApproved() async throws {
    let service = Approving(), desk = service.desk
    let pin = try await service.card()
    service.plan = (200, #"{"request":"r2","prompt":"let Cedar pay","nonce":"n","token":"t"}"#)
    await desk.decide(pin, approve: true)
    #expect(service.prompts.isEmpty && service.posts.isEmpty) // his finger is never asked for something else
    #expect(desk.notice(for: "cedar")?.text("Cedar").contains("has changed") == true)
    service.plan = expired
    await desk.decide(pin, approve: true)
    #expect(service.prompts.isEmpty && desk.notice(for: "cedar")?.text("Cedar") == "This request has expired.")
}

@MainActor @Test func expiredWhileThePromptWasUp() async throws {
    let service = Approving(), desk = service.desk
    let pin = try await service.card()
    service.answers = [expired]
    await desk.decide(pin, approve: true)
    #expect(desk.notice(for: "cedar")?.sent == false)
    #expect(desk.notice(for: "cedar")?.text("Cedar") == "This request has expired.")
    #expect(desk.approvalStep(for: pin) == nil)
}

@MainActor @Test func aLostDecisionIsRepeatedAsItWas() async throws {
    let service = Approving(), desk = service.desk
    let pin = try await service.card()
    service.answers = [nil, (503, "{}")]
    await desk.decide(pin, approve: true)
    #expect(desk.approvalStep(for: pin) == .unconfirmed && !desk.canDecide(pin))
    await desk.decide(pin, approve: false) // can't turn into something else
    #expect(service.posts.count == 2)
    service.answers = [(403, "{}")]
    await desk.retryDecision(pin)
    #expect(desk.approvalStep(for: pin) == .unconfirmed) // a later refusal says nothing about the first try
    service.answers = [approved]
    await desk.retryDecision(pin)
    #expect(Set(service.posts).count == 1 && service.posts.count == 4 && service.prompts.count == 1)
    #expect(desk.notice(for: "cedar")?.sent == true)
}

@MainActor @Test func lostAndThenRefusedStaysUnsure() async throws {
    let service = Approving(), desk = service.desk
    let pin = try await service.card()
    service.answers = [nil, (403, "{}")]
    await desk.decide(pin, approve: true)
    #expect(desk.approvalStep(for: pin) == .unconfirmed) // the first try may have been stored
}

@MainActor @Test func aRefusalSaysNothingWasSent() async throws {
    let service = Approving(), desk = service.desk
    let pin = try await service.card()
    func reason() -> String {
        if case .failed(let text)? = desk.approvalStep(for: pin) { return text }
        return ""
    }
    service.answers = [(403, "{}")]
    await desk.decide(pin, approve: true)
    #expect(reason() == "Nothing was sent. The service refused this.")
    service.plan = nil
    await desk.decide(pin, approve: true)
    #expect(reason().hasSuffix("couldn’t reach the service on this Mac."))
    #expect(service.posts.count == 1)
}

@MainActor @Test func onePromptAtATime() async throws {
    let service = Approving(), desk = service.desk
    let pin = try await service.card()
    let other = try #require(desk.pins(for: "cedar").first { $0.id != pin.id })
    #expect(desk.canDecide(other))
    service.answers = [approved]
    service.meanwhile = {
        #expect(!desk.canDecide(other) && !desk.canDecide(pin))
        await desk.decide(pin, approve: true)
    }
    await desk.decide(pin, approve: true)
    #expect(service.prompts.count == 1 && service.posts.count == 1)
    #expect(desk.canDecide(other))
}

@MainActor @Test func disconnectedWhileThePromptWasUp() async throws {
    let service = Approving(), desk = service.desk
    let pin = try await service.card()
    service.meanwhile = { desk.disconnect() }
    await desk.decide(pin, approve: true)
    #expect(service.prompts.count == 1 && service.posts.isEmpty && desk.approvalStep(for: pin) == nil)
}

@MainActor @Test func onlyWithTheServicesOffer() async throws {
    let service = Approving(), desk = service.desk
    service.request = nil // an older service, or approvals turned off
    let pin = try await service.card()
    #expect(pin.item?.needsApproval == true && pin.item?.canApprove == false)
    #expect(pin.item?.heading == "Cedar asks to press…")
    await desk.decide(pin, approve: true)
    #expect(service.reads == 0 && service.prompts.isEmpty)
}
