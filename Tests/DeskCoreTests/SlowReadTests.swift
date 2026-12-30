import Foundation
import Testing
@testable import DeskCore

// Seven people, and a service that answers when the test says so. Every fault
// David saw on 0.2.0 needs slow reads to show; a fast fixture hides them all.
@MainActor private final class Office {
    static let people = ["ash", "birch", "cedar", "elm", "fern", "hazel", "ivy"]
    var people = Office.people
    var requests = [String]()
    var held = [(path: String, resume: CheckedContinuation<Void, Never>)]()
    var hold: (String) -> Bool = { _ in false }
    var delay: (String) -> Duration = { _ in .zero }
    var fail = Set<String>()
    var latest = [String: String]()
    var newest = [String: String]()
    var status = [String: Int]()
    var posts = [String]()
    var team: [String: (state: String, health: String, questions: String)] = [:]
    lazy var desk = DeskSession { [weak self] in
        guard let self else { throw CancellationError() }
        return try await self.answer($0)
    }

    func open() async { await desk.openChat("code", port: "9898") }
    func count(_ suffix: String) -> Int { requests.filter { $0.hasSuffix(suffix) }.count }

    func release(_ suffix: String) async {
        let ready = held.filter { $0.path.hasSuffix(suffix) }
        held.removeAll { $0.path.hasSuffix(suffix) }
        ready.forEach { $0.resume.resume() }
        for _ in 0..<50 { await Task.yield() }
    }

    func arrives(_ suffix: String) async throws {
        let limit = ContinuousClock.now + .seconds(5)
        while !held.contains(where: { $0.path.hasSuffix(suffix) }) {
            try #require(ContinuousClock.now < limit, "no request for \(suffix)")
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    private func answer(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!, path = url.path
        requests.append(path)
        if request.httpMethod == "POST", path.hasSuffix("/send"),
           let body = try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any] {
            posts.append("\(path.split(separator: "/")[3]): \(body["text"] as! String)")
        }
        if hold(path) { await withCheckedContinuation { held.append((path, $0)) } }
        if delay(path) > .zero { try await Task.sleep(for: delay(path)) }
        if fail.contains(where: path.hasSuffix) { throw URLError(.timedOut) }
        let code = status.first { path.hasSuffix($0.key) }?.value ?? (path == "/pair" ? 303 : 200)
        return (Data(body(path, request.httpMethod).utf8),
                HTTPURLResponse(url: url, statusCode: code, httpVersion: nil,
                                headerFields: ["Set-Cookie": "desk=" + String(repeating: "a", count: 64)])!)
    }

    private func body(_ path: String, _ method: String?) -> String {
        if path.hasSuffix("/send") {
            return method == "POST" ? #"{"thread":"t","id":"sent","receipt":"accepted"}"# : #"{"nonce":"n","token":"t"}"#
        }
        if path.hasSuffix("/timeline") {
            let id = String(path.split(separator: "/").dropLast().last!)
            return """
            {"path":"\(path)","rows":[{"id":"\(newest[id] ?? "m-" + id)","time":"now","text":"Hello from \(id)","channel":"Desk",
              "direction":"employee","kind":"message","receipt":"delivered"}]}
            """
        }
        if path.hasSuffix("/employees") {
            let rows = self.people.map { #"{"id":"\#($0)","name":"\#($0.capitalized)","route":"configured","latest_reply_id":"\#(latest[$0] ?? "m-" + $0)"}"# }
            return #"{"path":"\#(path)","rows":[\#(rows.joined(separator: ","))]}"#
        }
        if path.hasSuffix("/inbox") {
            let rows = self.people.map { id -> String in
                let row = team[id] ?? ("waiting", "up", "ok")
                let needs = row.questions == "ok" ? #","needs_count":0"# : ""
                return """
                {"employee_id":"\(id)","employee":"\(id)","state":"\(row.state)","health":"\(row.health)",
                 "questions_state":"\(row.questions)"\(needs)}
                """
            }
            return """
            {"needs_you":[],"worth_noticing":[],"blockers":[],"you_could":[],"questions_incomplete":false,
             "team":[\(rows.joined(separator: ","))]}
            """
        }
        return "{}"
    }

    func labels(after age: Duration = .zero) -> Set<String> {
        Set((desk.chat?.employees.rows ?? []).map { desk.light(for: $0, at: .now + age).label })
    }
}

@MainActor @Test func firstClickSelectsAndStays() async throws {
    let office = Office(), desk = office.desk
    await office.open()
    let first = try #require(desk.destination)
    desk.edit("For Ash only", at: first)
    office.hold = { $0.hasSuffix("/fern/timeline") }

    let click = Task { await desk.chatRead(.employee("fern")) }
    try await office.arrives("/fern/timeline")
    #expect(desk.chat?.employee?.name == "Fern")
    #expect(desk.loadingHistory)
    #expect(desk.chat?.timeline.isEmpty == true) // never Ash's messages under Fern's name
    let target = try #require(desk.destination)
    #expect(target != first && desk.draft(at: target).isEmpty)

    // Neither more clicks nor a poll may restart the read already on its way.
    for _ in 0..<4 { await desk.chatRead(.employee("fern")) }
    await desk.pollChat()
    #expect(office.count("/fern/timeline") == 1)
    #expect(desk.chat?.employee?.id == "fern")

    await office.release("/fern/timeline")
    await click.value
    #expect(desk.chat?.timeline.map(\.text) == ["Hello from fern"])
    #expect(!desk.loadingHistory)
}

@MainActor @Test func lateReplyNeverLandsUnderAnotherName() async throws {
    let office = Office(), desk = office.desk
    await office.open()
    office.hold = { $0.hasSuffix("/fern/timeline") || $0.hasSuffix("/elm/timeline") }
    let one = Task { await desk.chatRead(.employee("fern")) }
    try await office.arrives("/fern/timeline")
    let two = Task { await desk.chatRead(.employee("elm")) }
    try await office.arrives("/elm/timeline")
    await office.release("/fern/timeline")
    await one.value
    #expect(desk.chat?.employee?.id == "elm" && desk.loadingHistory)
    #expect(desk.chat?.timeline.isEmpty == true)
    await office.release("/elm/timeline")
    await two.value
    #expect(desk.chat?.timeline.map(\.text) == ["Hello from elm"])
}

@MainActor @Test func openedChatsShowAtOnce() async throws {
    let office = Office(), desk = office.desk
    await office.open()
    await desk.chatRead(.employee("fern"))
    office.hold = { $0.hasSuffix("/timeline") }
    let back = Task { await desk.chatRead(.employee("ash")) }
    try await office.arrives("/ash/timeline")
    #expect(desk.chat?.employee?.id == "ash" && !desk.loadingHistory)
    #expect(desk.chat?.timeline.map(\.text) == ["Hello from ash"])
    await office.release("/ash/timeline")
    await back.value
}

@MainActor @Test func aSlowPeopleListHoldsUpNothing() async throws {
    let office = Office(), desk = office.desk
    await office.open()
    office.hold = { $0.hasSuffix("/employees") }
    let people = Task { await desk.pollPeople() }
    try await office.arrives("/employees")
    await desk.chatRead(.employee("fern"))
    #expect(desk.chat?.timeline.map(\.text) == ["Hello from fern"])
    let before = office.count("/fern/timeline")
    await desk.pollChat()
    #expect(office.count("/fern/timeline") == before + 1)
    await office.release("/employees")
    await people.value
    #expect(desk.chat?.employee?.id == "fern")
    #expect(desk.chat?.timeline.map(\.text) == ["Hello from fern"])
}

@MainActor @Test func choosingSomeoneWhileAMessageIsSent() async throws {
    let office = Office(), desk = office.desk
    await office.open()
    let ash = try #require(desk.destination)
    desk.edit("For Ash", at: ash)
    office.hold = { $0.hasSuffix("/ash/send") }
    let send = Task { await desk.compose(ash) }
    try await office.arrives("/ash/send")
    #expect(desk.canNavigate)
    await desk.chatRead(.employee("fern"))
    #expect(desk.chat?.employee?.id == "fern")
    #expect(desk.localBubbles(for: "fern").isEmpty)
    office.hold = { _ in false }
    await office.release("/ash/send")
    await send.value
    #expect(office.count("/ash/send") == 2 && office.count("/fern/send") == 0)
    #expect(desk.outgoing == nil && desk.chat?.employee?.id == "fern")
    #expect(desk.chat?.timeline.map(\.text) == ["Hello from fern"])
    await desk.chatRead(.employee("ash"))
    #expect(desk.localBubbles(for: "ash").map(\.text) == ["For Ash"]) // no echo in this fixture yet
}

// The list can be a full round behind the open chat.
@MainActor @Test func aReplyReadBeforeTheListCatchesUpStaysRead() async throws {
    let office = Office(), desk = office.desk
    await office.open()
    office.newest["ash"] = "m-new"
    await desk.pollChat()
    let ash = try #require(desk.destination)
    let row = try #require(desk.chat?.timeline.last)
    #expect(row.id == "m-new" && !desk.unread.contains("ash"))
    // The view only reports rows it is told to watch, so this must not wait for the list.
    #expect(desk.watchesForReading(row))
    desk.viewed("m-new", at: ash, active: true, visible: true)
    #expect(!desk.watchesForReading(row))
    await desk.chatRead(.employee("fern"))
    office.latest["ash"] = "m-new"
    await desk.pollPeople()
    #expect(!desk.unread.contains("ash"))
    office.latest["ash"] = "m-later"
    await desk.pollPeople()
    #expect(desk.unread == ["ash"])
}

@MainActor @Test func aSendNamesItsRecipientAfterASwitch() async throws {
    let office = Office(), desk = office.desk
    await office.open()
    let ash = try #require(desk.destination)
    desk.edit("For Ash", at: ash)
    office.hold = { $0.hasSuffix("/ash/send") }
    let send = Task { await desk.compose(ash) }
    try await office.arrives("/ash/send")
    await desk.chatRead(.employee("fern"))
    let sent = try #require(desk.outgoing)
    #expect(desk.recipient(of: sent) == "Ash")
    office.hold = { _ in false }
    await office.release("/ash/send")
    await send.value
}

// The refresh that follows a send must leave a person chosen meanwhile alone.
@MainActor @Test func aFinishedSendDoesNotRestartAClick() async throws {
    let office = Office(), desk = office.desk
    await office.open()
    let ash = try #require(desk.destination)
    desk.edit("For Ash", at: ash)
    office.hold = { $0.hasSuffix("/ash/send") || $0.hasSuffix("/fern/timeline") }
    let send = Task { await desk.compose(ash) }
    try await office.arrives("/ash/send")
    let click = Task { await desk.chatRead(.employee("fern")) }
    try await office.arrives("/fern/timeline")
    office.hold = { _ in false }
    await office.release("/ash/send")
    await send.value
    #expect(office.count("/fern/timeline") == 1)
    #expect(desk.chat?.employee?.id == "fern" && desk.loadingHistory)
    await office.release("/fern/timeline")
    await click.value
    #expect(desk.chat?.timeline.map(\.text) == ["Hello from fern"])
}

@MainActor @Test func choosingSomeoneClearsThePreviousError() async throws {
    let office = Office(), desk = office.desk
    await office.open()
    office.fail = ["/ash/timeline"]
    await desk.pollChat()
    #expect(desk.chatError == .unavailable)
    office.hold = { $0.hasSuffix("/fern/timeline") }
    let click = Task { await desk.chatRead(.employee("fern")) }
    try await office.arrives("/fern/timeline")
    #expect(desk.chatError == nil && desk.loadingHistory) // while loading, not only afterwards
    await office.release("/fern/timeline")
    await click.value
}

@MainActor @Test func aFailedSwitchKeepsTheChoice() async throws {
    let office = Office(), desk = office.desk
    await office.open()
    office.fail = ["/fern/timeline"]
    await desk.chatRead(.employee("fern"))
    #expect(desk.chat?.employee?.id == "fern" && desk.loadingHistory && desk.chatError == .unavailable)
    #expect(desk.chat?.employees.rows.count == 7)
    await desk.chatRead(.employee("elm"))
    #expect(desk.chatError == nil && !desk.loadingHistory)
    office.fail = []
    await desk.chatRead(.employee("fern"))
    #expect(desk.chat?.timeline.map(\.text) == ["Hello from fern"])
}

@MainActor @Test func refreshKeepsThePerson() async throws {
    let office = Office(), desk = office.desk
    await office.open()
    await desk.chatRead(.employee("fern"))
    await desk.chatRead(.start)
    #expect(desk.chat?.employee?.id == "fern")
    #expect(desk.chat?.timeline.map(\.text) == ["Hello from fern"])
}

@MainActor @Test func peopleShowBeforeTheFirstMessages() async throws {
    let office = Office(), desk = office.desk
    office.hold = { $0.hasSuffix("/timeline") }
    let open = Task { await office.open() }
    try await office.arrives("/ash/timeline")
    #expect(desk.chat?.employees.rows.count == 7 && desk.loadingHistory)
    #expect(office.labels() == ["Checking status…"])
    await office.release("/timeline")
    await open.value
    #expect(!desk.loadingHistory)
}

@MainActor @Test func lateStatusAgesInsteadOfVanishing() async throws {
    let office = Office(), desk = office.desk
    var now = ContinuousClock.now
    desk.sidebarTime = { now }
    await office.open()
    await desk.pollPins()
    #expect(office.labels() == ["Free · Idle"])
    // The reads measured on David's Mac took about ten seconds a round.
    #expect(office.labels(after: .seconds(45)) == ["Free · Idle"])
    #expect(desk.statusAge(at: .now + .seconds(45)) == nil)
    #expect(office.labels(after: .seconds(200)) == ["Free · Idle · 3 min ago"])
    #expect(desk.statusAge(at: .now + .seconds(200)) == "Status from 3 min ago")
    office.fail = ["/inbox", "/employees"]
    await desk.pollPins()
    await desk.pollPeople()
    #expect(office.labels() == ["Free · Idle"])
    #expect(desk.chatError == nil)
    office.fail = []
    now += .seconds(200)
    await desk.pollPins() // only one of the two sources is new
    #expect(office.labels(after: .seconds(200)) == ["Free · Idle · 3 min ago"])
    await desk.pollPeople()
    #expect(office.labels(after: .seconds(200)) == ["Free · Idle"])
}

@MainActor @Test func aRefusedInboxShowsNoOldStatus() async throws {
    let office = Office(), desk = office.desk
    await office.open()
    await desk.pollPins()
    office.status = ["/inbox": 403]
    await desk.pollPins()
    #expect(office.labels() == ["Status unavailable"])
}

@MainActor @Test func onlyTheUnreadablePersonIsUnknown() async throws {
    let office = Office(), desk = office.desk
    await office.open()
    office.team["elm"] = ("waiting", "up", "error")
    office.team["ivy"] = ("waiting", "up", "not_shared")
    office.team["ash"] = ("working", "route", "ok")
    await desk.pollPins()
    func label(_ id: String, after age: Duration = .zero) -> String? {
        desk.chat?.employees.rows.first { $0.id == id }.map { desk.light(for: $0, at: .now + age).label }
    }
    #expect(label("elm") == "Status unavailable")
    #expect(label("ivy") == "Free · Idle · Questions not shared")
    #expect(label("ash") == "Busy · Working")
    #expect(label("fern") == "Free · Idle")
    // One bad read keeps the last status, marked. A lasting failure doesn't.
    office.team["elm"] = nil
    await desk.pollPins()
    #expect(label("elm") == "Free · Idle")
    office.team["elm"] = ("unknown", "unknown", "error")
    await desk.pollPins()
    #expect(label("elm") == "Free · Idle · Last update failed")
    #expect(label("elm", after: .seconds(61)) == "Status unavailable")
}

// Real time, with the delays David had: 5 s for the people, 5 s for the inbox, 2 s for a chat.
@MainActor @Test func slowServiceInRealTime() async throws {
    let office = Office(), desk = office.desk
    await office.open()
    await desk.pollPins()
    office.delay = { $0.hasSuffix("/timeline") ? .seconds(2) : .seconds(5) }
    let start = ContinuousClock.now
    let polls = [
        Task { while !Task.isCancelled { await desk.pollChat(); try? await Task.sleep(for: .milliseconds(500)) } },
        Task { while !Task.isCancelled { await desk.pollPeople(); try? await Task.sleep(for: .seconds(2)) } },
        Task { while !Task.isCancelled { await desk.pollPins(); try? await Task.sleep(for: .seconds(2)) } }
    ]
    defer { polls.forEach { $0.cancel() } }
    try await Task.sleep(for: .seconds(1))
    let clicked = ContinuousClock.now
    let click = Task { await desk.chatRead(.employee("fern")) }
    var unknown = 0, wrong = 0
    var loaded: Duration?
    while ContinuousClock.now < start + .seconds(14) {
        try await Task.sleep(for: .milliseconds(50))
        if desk.chat?.employee?.id != "fern" { wrong += 1 }
        if office.labels() != ["Free · Idle"] { unknown += 1 }
        if loaded == nil, desk.chat?.employee?.id == "fern", !desk.loadingHistory { loaded = ContinuousClock.now - clicked }
    }
    await click.value
    #expect(wrong == 0 && unknown == 0)
    #expect(try #require(loaded) < .seconds(4))
}

@MainActor @Test func aSentMessageUnlocksDeskBeforeTheChatIsReadAgain() async throws {
    let office = Office(), desk = office.desk
    await office.open()
    let ash = try #require(desk.destination)
    desk.edit("One", at: ash)
    office.hold = { $0.hasSuffix("/ash/timeline") }
    let send = Task { await desk.compose(ash) }
    try await office.arrives("/ash/timeline")
    #expect(!desk.busy && desk.canCompose)
    #expect(desk.localBubbles(for: "ash").map(\.text) == ["One"])
    // A second message sent meanwhile goes out at once, and the first read can't unlock it early.
    office.hold = { $0.hasSuffix("/ash/send") || $0.hasSuffix("/ash/timeline") }
    desk.edit("Two", at: ash)
    let second = Task { await desk.compose(ash) }
    try await office.arrives("/ash/send")
    await office.release("/ash/timeline")
    await send.value
    #expect(desk.busy)
    office.hold = { _ in false }
    await office.release("/ash/send")
    await second.value
    #expect(!desk.busy)
    #expect(desk.localBubbles(for: "ash").map(\.text) == ["One", "Two"])
}

@MainActor @Test func peopleComeBeforeNeedsYou() async throws {
    let office = Office(), desk = office.desk
    office.hold = { $0.hasSuffix("/employees") || $0.hasSuffix("/timeline") }
    let open = Task { await office.open() }
    try await office.arrives("/employees")
    #expect(desk.openingPeople)
    await desk.pollPins()
    #expect(office.count("/inbox") == 0)
    await office.release("/employees")
    try await office.arrives("/ash/timeline")
    #expect(!desk.openingPeople) // the messages are still loading
    await desk.pollPins()
    #expect(office.count("/inbox") == 1)
    await office.release("/ash/timeline")
    await open.value
}

@MainActor @Test func needsYouStillLoadsWhenThePeopleListFails() async throws {
    let office = Office(), desk = office.desk
    office.fail = ["/employees"]
    await office.open()
    #expect(!desk.openingPeople)
    await desk.pollPins()
    #expect(office.count("/inbox") == 1)
}

@MainActor private func write(_ text: String, to person: String, _ desk: DeskSession) async throws {
    await desk.chatRead(.employee(person))
    let target = try #require(desk.destination)
    desk.edit(text, at: target)
    await desk.compose(target)
}

@MainActor @Test func aFailedSendHoldsUpOnlyThatChat() async throws {
    let office = Office(), desk = office.desk
    await office.open()
    office.fail = ["/elm/send"]
    try await write("One", to: "elm", desk)
    try await write("Two", to: "elm", desk)
    #expect(desk.stopped(for: "elm")?.state == .notSent)
    #expect(desk.localBubbles(for: "elm").map(\.status) == [.stopped, .waiting])

    try await write("Hello", to: "ivy", desk)
    #expect(office.posts == ["ivy: Hello"])
    #expect(desk.stopped(for: "ivy") == nil && desk.canCompose)
    #expect(desk.localBubbles(for: "ivy").map(\.status) == [.sent])
    #expect(desk.unsent.map(\.text) == ["One"] && desk.unsentCount == 2)

    office.fail = []
    await desk.retrySubmission(try #require(desk.stopped(for: "elm")).id)
    #expect(office.posts == ["ivy: Hello", "elm: One", "elm: Two"])
    #expect(desk.unsent.isEmpty && desk.unsentCount == 0)
}

@MainActor @Test func twoPeopleCanEachHaveAFailedSend() async throws {
    let office = Office(), desk = office.desk
    await office.open()
    office.fail = ["/send"]
    try await write("For Ivy", to: "ivy", desk)
    try await write("For Elm", to: "elm", desk)
    #expect(desk.unsent.map(\.text) == ["For Elm", "For Ivy"])
    desk.dismissChat(try #require(desk.stopped(for: "elm")).id)
    #expect(desk.unsent.map(\.text) == ["For Ivy"])
}

@MainActor @Test func writingToSomeoneElseWhileAMessageIsOnItsWay() async throws {
    let office = Office(), desk = office.desk
    await office.open()
    let ash = try #require(desk.destination)
    desk.edit("For Ash", at: ash)
    office.hold = { $0.hasSuffix("/ash/send") }
    let send = Task { await desk.compose(ash) }
    try await office.arrives("/ash/send")
    try await write("For Fern", to: "fern", desk)
    // Ash's message is not above it in this chat, so it doesn't claim to wait for one.
    #expect(desk.localBubbles(for: "fern").map(\.status) == [.sending])
    office.fail = ["/ash/send"]
    office.hold = { _ in false }
    await office.release("/ash/send")
    await send.value
    #expect(office.posts == ["fern: For Fern"])
    #expect(desk.unsent.map(\.employee) == ["ash"])
}

@MainActor @Test func anEditedMessageKeepsItsPlace() async throws {
    let office = Office(), desk = office.desk
    await office.open()
    office.fail = ["/elm/send"]
    try await write("Frist", to: "elm", desk)
    try await write("Second", to: "elm", desk)
    let elm = try #require(desk.destination)
    desk.edit("Third", at: elm)
    let failed = try #require(desk.stopped(for: "elm"))
    #expect(desk.canEdit(failed))
    desk.editChat(failed.id)
    #expect(desk.draft(at: elm) == "Frist\n\nThird") // Nothing he already wrote is lost.
    #expect(desk.stopped(for: "elm")?.state == .held)
    office.fail = []
    desk.edit("First", at: elm)
    await desk.compose(elm)
    #expect(office.posts == ["elm: First", "elm: Second"])
}

@MainActor @Test(arguments: ["", "Third", "One"])
func editingTwoStoppedMessagesKeepsTheirOrder(written: String) async throws {
    let office = Office(), desk = office.desk
    await office.open()
    office.fail = ["/elm/send"]
    try await write("One", to: "elm", desk)
    try await write("Two", to: "elm", desk)
    let elm = try #require(desk.destination)
    desk.edit(written, at: elm)
    desk.editChat(try #require(desk.stopped(for: "elm")).id)
    desk.editChat(try #require(desk.stopped(for: "elm")).id)
    #expect(desk.draft(at: elm) == (["One", "Two"] + (written.isEmpty ? [] : [written])).joined(separator: "\n\n"))
    #expect(desk.stopped(for: "elm") == nil)
}

@MainActor @Test func aSecondEditedMessageLosesNothingHeChanged() async throws {
    let office = Office(), desk = office.desk
    await office.open()
    office.fail = ["/elm/send"]
    for text in ["One", "Two", "Three"] { try await write(text, to: "elm", desk) }
    let elm = try #require(desk.destination)
    desk.edit("Mine", at: elm)
    desk.editChat(try #require(desk.stopped(for: "elm")).id)
    desk.edit("One, better\n\nMine too", at: elm)
    desk.editChat(try #require(desk.stopped(for: "elm")).id)
    #expect(desk.draft(at: elm) == "One, better\n\nMine too\n\nTwo")
    #expect(desk.stopped(for: "elm")?.text == "Three")
}

@MainActor @Test func aSecondEditedMessageDoesNotSplitASentenceHeAddedTo() async throws {
    let office = Office(), desk = office.desk
    await office.open()
    office.fail = ["/elm/send"]
    for text in ["One", "Two"] { try await write(text, to: "elm", desk) }
    let elm = try #require(desk.destination)
    desk.edit("Third", at: elm)
    desk.editChat(try #require(desk.stopped(for: "elm")).id)
    desk.edit("One\n\nAnd Third", at: elm)
    desk.editChat(try #require(desk.stopped(for: "elm")).id)
    #expect(desk.draft(at: elm) == "One\n\nAnd Third\n\nTwo")
    #expect(desk.stopped(for: "elm") == nil)
}

@MainActor @Test func aSecondEditedMessageStaysAboveWhenHeRemovedTheFirst() async throws {
    let office = Office(), desk = office.desk
    await office.open()
    office.fail = ["/elm/send"]
    for text in ["One", "Two"] { try await write(text, to: "elm", desk) }
    let elm = try #require(desk.destination)
    desk.edit("Third", at: elm)
    desk.editChat(try #require(desk.stopped(for: "elm")).id)
    desk.edit("Third", at: elm)
    desk.editChat(try #require(desk.stopped(for: "elm")).id)
    #expect(desk.draft(at: elm) == "Two\n\nThird")
}

@MainActor @Test func deletingAFailedMessageSendsNothingByItself() async throws {
    let office = Office(), desk = office.desk
    await office.open()
    office.fail = ["/elm/send"]
    try await write("One", to: "elm", desk)
    try await write("Two", to: "elm", desk)
    office.fail = []
    desk.dismissChat(try #require(desk.stopped(for: "elm")).id)
    #expect(desk.stopped(for: "elm")?.state == .held && office.posts.isEmpty)
    try await write("Three", to: "elm", desk)
    #expect(office.posts.isEmpty)
    await desk.retrySubmission(try #require(desk.stopped(for: "elm")).id)
    #expect(office.posts == ["elm: Two", "elm: Three"])
}

@MainActor @Test func aMessageThatMayHaveArrivedCannotBeEdited() async throws {
    let office = Office(), desk = office.desk
    await office.open()
    office.hold = { $0.hasSuffix("/ash/send") }
    let ash = try #require(desk.destination)
    desk.edit("Pay it", at: ash)
    let send = Task { await desk.compose(ash) }
    try await office.arrives("/ash/send")
    office.hold = { $0.hasSuffix("/ash/send") && office.posts.count == 1 }
    await office.release("/ash/send") // the authorization
    try await office.arrives("/ash/send")
    office.fail = ["/ash/send"]
    office.hold = { _ in false }
    await office.release("/ash/send") // the message itself, whose answer is lost
    await send.value
    let sent = try #require(desk.stopped(for: "ash"))
    #expect(sent.state == .unconfirmed && sent.canRetry && !desk.canEdit(sent))
    desk.editChat(sent.id)
    #expect(desk.stopped(for: "ash")?.id == sent.id && desk.draft(at: ash).isEmpty)
}

// MARK: people who come and go while Desk is open

@MainActor @Test func someoneNewAppearsAndNothingElseMoves() async throws {
    let office = Office()
    await office.open()
    await office.desk.chatRead(.employee("cedar"))
    let target = try #require(office.desk.destination)
    office.desk.edit("half a thought", at: target)
    office.people.append("juno")
    await office.desk.pollPeople()
    #expect(office.desk.chat?.employees.rows.last?.name == "Juno")
    #expect(office.desk.chat?.employee?.id == "cedar")
    #expect(office.desk.chat?.timeline.map(\.id) == ["m-cedar"])
    #expect(office.desk.destination == target)
    #expect(office.desk.draft(at: target) == "half a thought")
    #expect(office.desk.paired && office.desk.chatError == nil)
    #expect(office.count("/pair") == 1)
}

// Either read can notice first: the people list, or the open chat with a 404.
@MainActor @Test(arguments: [true, false])
func whenTheOpenPersonLeavesOnlyTheirChatCloses(listFirst: Bool) async throws {
    let office = Office()
    await office.open()
    await office.desk.chatRead(.employee("ash"))
    let ash = try #require(office.desk.destination)
    office.desk.edit("for ash", at: ash)
    await office.desk.chatRead(.employee("cedar"))
    office.people.removeAll { $0 == "cedar" }
    office.status["cedar/timeline"] = 404
    if listFirst { await office.desk.pollPeople() } else { await office.desk.pollChat() }
    for _ in 0..<2 { // and it stays that way
        let chat = try #require(office.desk.chat)
        #expect(chat.left?.id == "cedar")
        #expect(chat.employee == nil && chat.history == nil) // nobody else opens under his fingers
        #expect(office.desk.destination == nil)
        #expect(chat.employees.rows.count == 6)
        #expect(office.desk.chatError == nil && office.desk.paired)
        await office.desk.pollPeople()
        await office.desk.pollChat()
    }
    await office.desk.chatRead(.employee("ash"))
    #expect(office.desk.chat?.left == nil)
    #expect(office.desk.chat?.timeline.map(\.id) == ["m-ash"])
    #expect(office.desk.draft(at: ash) == "for ash")
}

// Both reads run side by side in the open app. The chat's answer comes after the list already closed it.
@MainActor @Test(arguments: [404, 200])
func aLateAnswerAboutSomeoneWhoLeftChangesNothing(status: Int) async throws {
    let office = Office()
    await office.open()
    await office.desk.chatRead(.employee("cedar"))
    office.status["cedar/timeline"] = status
    office.hold = { $0.hasSuffix("cedar/timeline") }
    let late = Task { await office.desk.pollChat() }
    try await office.arrives("cedar/timeline")
    office.people.removeAll { $0 == "cedar" }
    await office.desk.pollPeople()
    #expect(office.desk.chat?.left?.id == "cedar")
    await office.release("cedar/timeline")
    await late.value
    #expect(office.desk.chat?.left?.id == "cedar")
    #expect(office.desk.chat?.history == nil)
    #expect(office.desk.chatError == nil)
}

// The open chat says 404, and while Desk reads the list to see why, the usual list read is faster. Or no list comes.
// 0 is a timeout. The answer comes after the list already said that they left.
@MainActor @Test(arguments: [0, 503, 403, 409])
func aLateErrorAboutSomeoneWhoLeftChangesNothing(status: Int) async throws {
    let office = Office()
    await office.open()
    await office.desk.chatRead(.employee("cedar"))
    if status == 0 { office.fail = ["cedar/timeline"] } else { office.status["cedar/timeline"] = status }
    office.hold = { $0.hasSuffix("cedar/timeline") }
    let poll = Task { await office.desk.pollChat() }
    try await office.arrives("cedar/timeline")
    office.people.removeAll { $0 == "cedar" }
    await office.desk.pollPeople()
    await office.release("cedar/timeline")
    await poll.value
    #expect(office.desk.chat?.left?.id == "cedar")
    #expect(office.desk.chat?.employees.rows.count == 6)
    #expect(office.desk.chatError == nil && office.desk.paired)
    await office.desk.chatRead(.employee("ash"))
    #expect(office.desk.chat?.timeline.map(\.id) == ["m-ash"] && office.desk.chatError == nil)
}

@MainActor @Test func aLoginThatEndsInALateAnswerIsOver() async throws {
    let office = Office()
    await office.open()
    await office.desk.chatRead(.employee("cedar"))
    office.status["cedar/timeline"] = 401
    office.hold = { $0.hasSuffix("cedar/timeline") }
    let poll = Task { await office.desk.pollChat() }
    try await office.arrives("cedar/timeline")
    office.people.removeAll { $0 == "cedar" }
    await office.desk.pollPeople()
    await office.release("cedar/timeline")
    await poll.value
    #expect(!office.desk.paired && office.desk.chat == nil)
}

@MainActor @Test(arguments: [0, 503])
func tryingAgainEndsWhenTheOpenPersonLeaves(status: Int) async throws {
    let office = Office()
    await office.open()
    await office.desk.chatRead(.employee("cedar"))
    if status == 0 { office.fail = ["cedar/timeline"] } else { office.status["cedar/timeline"] = status }
    await office.desk.pollChat()
    await office.desk.pollPeople()
    // Still listed: the note stays, because Desk really is trying again.
    #expect(office.desk.chat?.employee?.id == "cedar" && office.desk.chatError == .unavailable)
    office.people.removeAll { $0 == "cedar" }
    await office.desk.pollPeople()
    #expect(office.desk.chat?.left?.id == "cedar" && office.desk.chatError == nil)
    await office.desk.pollChat()
    #expect(office.desk.chatError == nil)
}

@MainActor @Test(arguments: [true, false])
func whileDeskChecksWhoLeft(theUsualReadIsFaster: Bool) async throws {
    let office = Office()
    await office.open()
    await office.desk.chatRead(.employee("cedar"))
    office.people.removeAll { $0 == "cedar" }
    office.status["cedar/timeline"] = 404
    office.hold = { $0.hasSuffix("/employees") }
    let check = Task { await office.desk.pollChat() }
    try await office.arrives("/employees")
    if theUsualReadIsFaster {
        office.hold = { _ in false }
        await office.desk.pollPeople()
        #expect(office.desk.chat?.left?.id == "cedar")
    } else {
        office.fail = ["/employees"]
    }
    await office.release("/employees")
    await check.value
    #expect(office.desk.chat != nil && office.desk.chatError == nil)
    office.fail = []
    office.hold = { _ in false }
    await office.desk.pollChat()
    #expect(office.desk.chat?.left?.id == "cedar" && office.desk.chatError == nil)
}

@MainActor @Test func aLoginThatEndsDuringThatCheckIsOver() async throws {
    let office = Office()
    await office.open()
    office.status = ["ash/timeline": 404, "/employees": 401]
    await office.desk.pollChat()
    #expect(!office.desk.paired)
    #expect(office.desk.message == ChatError.expired.description)
}

@MainActor @Test func someoneWhoIsBackOpensAgain() async throws {
    let office = Office()
    await office.open()
    await office.desk.chatRead(.employee("cedar"))
    office.people.removeAll { $0 == "cedar" }
    await office.desk.pollPeople()
    office.people = Office.people
    await office.desk.pollPeople()
    await office.desk.pollChat()
    #expect(office.desk.chat?.employee?.id == "cedar")
    #expect(office.desk.chat?.left == nil)
    #expect(office.desk.chat?.timeline.map(\.id) == ["m-cedar"])
}

@MainActor @Test func aMissingChatOfSomeoneStillListedIsStillAnError() async throws {
    let office = Office()
    await office.open()
    await office.desk.chatRead(.employee("cedar"))
    office.status["cedar/timeline"] = 404
    await office.desk.pollChat()
    #expect(office.desk.chatError == .missing)
}
