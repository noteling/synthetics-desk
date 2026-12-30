import Foundation
import Testing
@testable import DeskCore

@MainActor private final class Fixing {
    var fixes: String? = #"[{"action":"restart","label":"Restart","text":"Cedar isn’t running"}]"#
    var health = "down"
    var unavailable = false
    var plan = (200, #"{"title":"Restart Cedar?","text":"It starts again.","confirm":"Restart","seen":"100","nonce":"n","token":"t"}"#)
    /// Holds the next inbox read until the test lets it go.
    var hold = false
    var held: CheckedContinuation<Void, Never>?
    private(set) var inboxReads = 0
    /// What each POST gets, or nil for a lost connection.
    var answers = [(Int, String)?]()
    var paths = [String](), posts = [[String: String]]()
    lazy var desk = DeskSession { [weak self] in
        guard let self else { throw CancellationError() }
        let reply = try self.handle($0)
        if $0.url!.path == "/api/v1/inbox" {
            self.inboxReads += 1
            if self.hold {
                self.hold = false
                await withCheckedContinuation { self.held = $0 }
            }
        }
        return reply
    }

    private func handle(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        let path = request.url!.path
        func reply(_ code: Int, _ body: String) -> (Data, HTTPURLResponse) {
            (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil,
                headerFields: ["Set-Cookie": "desk=" + String(repeating: "a", count: 64)])!)
        }
        if path == "/pair" { return reply(303, "") }
        if path.hasSuffix("/employees") {
            return reply(200, #"{"path":"\#(path)","rows":[{"id":"cedar","name":"Cedar","route":"configured","unavailable":\#(unavailable)}]}"#)
        }
        if path.hasSuffix("/timeline") { return reply(200, #"{"path":"\#(path)","rows":[]}"#) }
        if path == "/api/v1/inbox" {
            return reply(200, """
            {"needs_you":[],"worth_noticing":[],"blockers":[],"you_could":[],"questions_incomplete":false,
             "team":[{"employee_id":"cedar","employee":"Cedar","state":"blocked","health":"\(health)",
                      "questions_state":"ok","needs_count":0\(fixes.map { ",\"fixes\":" + $0 } ?? "")}]}
            """)
        }
        paths.append((request.httpMethod ?? "GET") + " " + path)
        guard request.httpMethod == "POST" else { return reply(plan.0, plan.1) }
        #expect(request.value(forHTTPHeaderField: "Origin") == "http://127.0.0.1:9898")
        posts.append(try JSONDecoder().decode([String: String].self, from: request.httpBody!))
        guard let answer = answers.removeFirst() else { throw URLError(.networkConnectionLost) }
        return reply(answer.0, answer.1)
    }

    func open() async {
        await desk.openChat("code", port: "9898")
        await desk.pollPins()
    }

    func ask() async throws {
        await open()
        await desk.askFix(try #require(desk.fixes(for: "cedar").first), for: "cedar")
    }
}

private let done = (200, #"{"receipt":"done","text":"Cedar is running again."}"#)

@MainActor @Test func aFixAsksFirstAndSendsWhatWasShown() async throws {
    let service = Fixing(), desk = service.desk
    try await service.ask()
    guard case .ready(_, let plan)? = desk.fixStep(for: "cedar") else { Issue.record("no confirmation"); return }
    #expect(plan.title == "Restart Cedar?" && plan.confirm == "Restart")
    #expect(service.paths == ["GET /api/v1/fix/cedar/restart"])
    service.answers = [done]
    let click = desk.startFix(for: "cedar")
    #expect(desk.startFix(for: "cedar") == nil) // a second press while the first is on its way
    await click?.value
    #expect(service.posts == [["nonce": "n", "token": "t", "seen": "100"]])
    #expect(desk.fixStep(for: "cedar") == .said("Cedar is running again."))
}

@MainActor @Test func cancelChangesNothing() async throws {
    let service = Fixing(), desk = service.desk
    try await service.ask()
    desk.cancelFix(for: "cedar")
    #expect(desk.fixStep(for: "cedar") == nil && desk.startFix(for: "cedar") == nil)
    #expect(service.posts.isEmpty)
}

@MainActor @Test func aLostReplyRepeatsTheSameClick() async throws {
    let service = Fixing(), desk = service.desk
    try await service.ask()
    service.answers = [nil, (503, #"{"error":"not_confirmed"}"#), done]
    await desk.startFix(for: "cedar")?.value
    guard case .unconfirmed? = desk.fixStep(for: "cedar") else { Issue.record("claimed to know"); return }
    desk.cancelFix(for: "cedar") // it may have happened, so it can't be called off
    await desk.startFix(for: "cedar")?.value
    #expect(service.posts.count == 3 && Set(service.posts).count == 1)
    #expect(desk.fixStep(for: "cedar") == .said("Cedar is running again."))
}

@MainActor @Test func aRefusalSaysWhyInTheServicesWords() async throws {
    let service = Fixing(), desk = service.desk
    try await service.ask()
    service.answers = [(409, #"{"error":"busy","message":"Cedar is still finishing some work."}"#)]
    await desk.startFix(for: "cedar")?.value
    #expect(service.posts.count == 1)
    #expect(desk.fixStep(for: "cedar") == .said("Cedar is still finishing some work."))
    service.plan = (500, "")
    await desk.askFix(try #require(desk.fixes(for: "cedar").first), for: "cedar")
    #expect(desk.fixStep(for: "cedar") == .said("Desk couldn’t check this. Nothing was changed."))
}

/// A bare refusal speaks only for its own try. One that got no answer may still have acted.
@MainActor @Test func aRefusalAfterALostReplyDoesNotClaimNothingChanged() async throws {
    let unsure = FixStep.said("Desk can’t tell whether this went through. Check the status in a minute.")
    let service = Fixing(), desk = service.desk
    try await service.ask()
    service.answers = [nil, (403, "{}")]
    await desk.startFix(for: "cedar")?.value
    #expect(desk.fixStep(for: "cedar") == unsure)

    let again = Fixing()
    try await again.ask()
    again.answers = [nil, nil, (403, "{}")]
    await again.desk.startFix(for: "cedar")?.value
    await again.desk.startFix(for: "cedar")?.value
    #expect(again.posts.count == 3 && again.desk.fixStep(for: "cedar") == unsure)

    let refused = Fixing()
    try await refused.ask()
    refused.answers = [(403, "{}")]
    await refused.desk.startFix(for: "cedar")?.value
    #expect(refused.desk.fixStep(for: "cedar") == .said("The service refused this. Nothing was changed."))
}

@MainActor @Test func anEndedSessionEndsTheFix() async throws {
    let service = Fixing(), desk = service.desk
    try await service.ask()
    service.answers = [(401, "{}")]
    await desk.startFix(for: "cedar")?.value
    #expect(!desk.paired && desk.fixStep(for: "cedar") == nil)
}

/// An older service sends none, and a damaged list hides only the buttons.
@MainActor @Test(arguments: [nil, "null", "[]", "7", #"[{"action":"restart"}]"#,
                             #"[{"action":"../x","label":"X","text":""}]"#])
func noFixesStillShowsTheStatus(_ list: String?) async throws {
    let service = Fixing()
    service.fixes = list
    await service.open()
    #expect(service.desk.fixes(for: "cedar").isEmpty)
    #expect(service.desk.inbox?.teamRows?.count == 1)
}

@Test func aRunningFixSaysWhatIsHappening() {
    func doing(_ action: String, _ label: String) -> String { Fix(action: action, label: label, text: "").doing }
    #expect(doing("restart", "Restart") == "Restarting…")
    #expect(doing("raise_limit", "Raise today’s limit") == "Raising today’s limit…")
    #expect(doing("later", "Something new") == "Something new…")
}

private let restart = #"{"action":"restart","label":"Restart","text":"Cedar isn’t running"}"#
private let connection = #"{"action":"start_adapter","label":"Start connection","text":"Cedar’s message connection isn’t running"}"#

/// No Restart to offer: say what the person can do instead. Another button doesn't start anyone, and a list
/// that can't be read may have held a Restart.
@MainActor @Test(arguments: [
    ("down", nil, true), ("down", "[]", true), ("down", "[\(connection)]", true),
    ("down", "[\(restart)]", false), ("down", "[\(restart),\(connection)]", false),
    ("down", "7", false), ("down", #"[{"action":"restart"}]"#, false),
    ("down", #"[{"action":"restart","label":"","text":""}]"#, false),
    ("up", nil, false), ("limit", nil, false), ("paused", nil, false),
] as [(String, String?, Bool)])
func someoneDeskCantStartGetsAHint(health: String, fixes: String?, hint: Bool) async throws {
    let service = Fixing()
    service.health = health
    service.fixes = fixes
    await service.open()
    let cedar = try #require(service.desk.chat?.employees.rows.first)
    let text = service.desk.hint(for: cedar)
    #expect((text != nil) == hint)
    if hint { #expect(text?.hasPrefix("Cedar isn’t running") == true && text?.contains("Terminal") == true) }
}

/// A message starts the missed check, so the line says so. A stopped connection beside it changes nothing.
@MainActor @Test(arguments: [nil, "[\(connection)]"])
func aStoppedCheckSaysToSendAMessage(fixes: String?) async throws {
    let service = Fixing()
    service.health = "quarantine"
    service.fixes = fixes
    await service.open()
    let cedar = try #require(service.desk.chat?.employees.rows.first)
    #expect(service.desk.hint(for: cedar)
        == "One of Cedar’s regular checks stopped. Send Cedar a message: that wakes them, and they can finish it.")
}

@MainActor @Test func nobodyIsToldToWriteToSomeoneWhoCantBeReached() async throws {
    let service = Fixing()
    service.health = "quarantine"
    service.unavailable = true
    await service.open()
    #expect(service.desk.hint(for: try #require(service.desk.chat?.employees.rows.first)) == nil)
}

/// The band says "running again", so the header can't go on saying "Not running".
@MainActor @Test func aFinishedFixDropsTheStatusFromBeforeIt() async throws {
    let service = Fixing(), desk = service.desk
    try await service.ask()
    let cedar = try #require(desk.chat?.employees.rows.first)
    #expect(desk.light(for: cedar).words == "Off · Not running")
    let before = service.inboxReads
    service.answers = [done]
    service.health = "unknown" // just started: it hasn't published its status yet
    service.hold = true
    let click = desk.startFix(for: "cedar")
    while service.held == nil { await Task.yield() }
    #expect(desk.fixStep(for: "cedar") == .said("Cedar is running again."))
    #expect(desk.light(for: cedar).state == .checking) // the new status is still on its way
    #expect(desk.light(for: cedar, at: .now + .seconds(61)).state == .unavailable) // and may never come
    service.held?.resume()
    await click?.value
    #expect(service.inboxReads == before + 1)
    #expect(desk.light(for: cedar).state == .checking) // read, but it says nothing yet
    #expect(desk.light(for: cedar, at: .now + .seconds(61)).state == .unavailable) // never the old "Not running"
    service.health = "down" // it stopped again: a status from after the fix counts
    await desk.pollPins()
    #expect(desk.light(for: cedar).words == "Off · Not running")
}

/// A read that started before the fix describes how they were, even when it arrives after.
@MainActor @Test func aReadFromBeforeTheFixDoesNotCount() async throws {
    let service = Fixing(), desk = service.desk
    try await service.ask()
    let cedar = try #require(desk.chat?.employees.rows.first)
    service.hold = true
    let early = Task { await desk.pollPins() }
    while service.held == nil { await Task.yield() }
    service.health = "unknown"
    service.answers = [done]
    let reads = service.inboxReads
    await desk.startFix(for: "cedar")?.value
    #expect(service.inboxReads == reads + 1) // the fix doesn't wait for the next poll
    service.held?.resume()
    await early.value
    #expect(desk.light(for: cedar).state == .checking)
}

/// The same for the owner's own Refresh, which the fix can't call off.
@MainActor @Test func aRefreshFromBeforeTheFixDoesNotCount() async throws {
    let service = Fixing(), desk = service.desk
    try await service.ask()
    let cedar = try #require(desk.chat?.employees.rows.first)
    service.hold = true
    let early = Task { await desk.refresh() }
    while service.held == nil { await Task.yield() }
    service.answers = [done]
    await desk.startFix(for: "cedar")?.value
    service.held?.resume()
    await early.value
    #expect(desk.light(for: cedar).state == .checking)
    service.health = "unknown"
    await desk.pollPins()
    #expect(desk.light(for: cedar).state == .checking)
}

/// Told to start, but not running yet: "Not running" is still the truth.
@MainActor @Test func anUnfinishedFixKeepsTheStatus() async throws {
    let service = Fixing(), desk = service.desk
    try await service.ask()
    let cedar = try #require(desk.chat?.employees.rows.first)
    service.answers = [(200, #"{"receipt":"unconfirmed","text":"Cedar was told to start but isn’t running yet."}"#)]
    service.hold = true
    let click = desk.startFix(for: "cedar")
    while service.held == nil { await Task.yield() }
    #expect(desk.light(for: cedar).words == "Off · Not running")
    service.held?.resume()
    await click?.value
}
