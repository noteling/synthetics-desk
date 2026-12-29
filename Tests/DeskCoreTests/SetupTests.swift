import Foundation
import Testing
@testable import DeskCore

private let id = String(repeating: "ab", count: 32)

private func planned(_ change: [String: Any] = [:]) -> String {
    let plan: [String: Any] = [
        "id": id, "engine": "0.4.0", "python": "/p", "package": "/k", "root": "/r", "port": 8766, "human": "dana",
        "employees": [["id": "employee-1", "name": "Fern", "home": "/r/fern", "new": true]],
        "left_out": [["home": "/r/moss", "why": "retired"]], "no_longer": [], "approvals": true, "first": true,
        "changes": true, "signs_out": false, "can": ["read your direct chats"], "later": 1]
    return line(["v": 1, "plan": plan.merging(change) { $1 }])
}
private func line(_ value: [String: Any]) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]),
           as: UTF8.self)
}
private func refused(_ code: String, unchanged: Bool? = nil, _ facts: [String: Any] = [:]) -> String {
    var error = facts.merging(["code": code, "message": "Run: synthetics desk setup"]) { $1 }
    error["unchanged"] = unchanged
    return line(["v": 1, "error": error])
}
private let finished = line(["v": 1, "done": ["root": "/r", "port": 8766, "employees": [
    ["id": "employee-1", "name": "Fern", "home": "/r/fern", "started": true]]]])

/// Launch agents and a "python" that is a small script, so each test decides what Synthetics answers.
/// A test keeps its Mac until the last command has ended: it deletes its folder when it goes away.
private final class Mac {
    let folder: URL
    var agents: URL { folder.appending(path: "LaunchAgents") }
    var python: String { folder.appending(path: "python").path }
    /// As realpath gives it, the way Desk names it.
    let root: String

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "desk-setup-" + UUID().uuidString)
        for name in ["", "LaunchAgents", "people/fern", "people/ash", "app"] {
            try FileManager.default.createDirectory(at: folder.appending(path: name), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        let real = realpath(folder.path, nil)!
        defer { free(real) }
        root = String(cString: real) + "/people"
        try answer(plan: planned())
    }
    deinit { try? FileManager.default.removeItem(at: folder) }

    /// The script writes down its arguments, then answers as told.
    func answer(plan: String, status: Int = 0, apply: String = finished, applyStatus: Int = 0) throws {
        try script("""
        if [ "$4" = plan ]; then printf '%s' '\(plan)'; exit \(status); fi
        printf '%s' '\(apply)'; exit \(applyStatus)
        """)
    }
    func script(_ text: String) throws {
        try Data(("#!/bin/sh\necho \"$@\" >> \"$(dirname \"$0\")/calls\"\n" + text + "\n").utf8)
            .write(to: URL(fileURLWithPath: python))
        chmod(python, 0o700)
    }
    var calls: [String] {
        (try? String(contentsOf: folder.appending(path: "calls"), encoding: .utf8))?
            .split(separator: "\n").map(String.init) ?? []
    }

    @discardableResult
    func agent(_ home: String, label: String? = nil, python: String? = nil, package: String? = "/the/package",
               arguments: [String]? = nil, marked: Bool = true) throws -> URL {
        let label = label ?? "com.synthetics.worker." + home
        var value: [String: Any] = ["Label": label, "RunAtLoad": true, "ProgramArguments":
            arguments ?? [python ?? self.python, "-u", "-m", "synthetics", "--home", root + "/" + home, "work"]]
        value["EnvironmentVariables"] = package.map { ["PYTHONPATH": $0, "HOME": "/h"] } ?? [:]
        var text = String(decoding: try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0),
                          as: UTF8.self)
        if marked {
            text = text.replacingOccurrences(of: "<plist version", with:
                "<!-- Managed by Synthetics launch-agent helper v1. -->\n<plist version")
        }
        let file = agents.appending(path: "com.synthetics.worker." + home + ".plist")
        try Data(text.utf8).write(to: file)
        chmod(file.path, 0o600)
        return file
    }
    var finder: InstalledFinder { InstalledFinder(agents: agents) }
    var app: URL { folder.appending(path: "app") }
    @MainActor func flow() -> SetupFlow { SetupFlow(folder: app, finder: finder) }
    func command(_ choice: SetupCommand.Choice = .init()) -> SetupCommand {
        SetupCommand(installed: Installed(python: python, package: "/the/package", root: root), choice: choice, folder: app)
    }
}

private func plan(in step: SetupFlow.Step?) -> SetupPlan? {
    if case .plan(let plan, _)? = step { plan } else { nil }
}
private func stopped(_ step: SetupFlow.Step?) -> String? {
    if case .stopped(let text)? = step { text } else { nil }
}

@Test func theEmployeesLaunchAgentsSayWhereSyntheticsIs() throws {
    let mac = try Mac()
    #expect(mac.finder.find().isEmpty)
    try mac.agent("fern")
    try mac.agent("ash")
    #expect(mac.finder.find() == [Installed(python: mac.python, package: "/the/package", root: mac.root,
                                            homes: ["ash", "fern"])])
    // The one most employees use comes first.
    try mac.agent("ash", python: "/a/python")
    try FileManager.default.createDirectory(atPath: mac.root + "/moss", withIntermediateDirectories: false)
    try mac.agent("moss")
    #expect(mac.finder.find().map(\.homes) == [["fern", "moss"], ["ash"]])
}

@Test func onlyALaunchAgentNobodyElseCanWriteCounts() throws {
    let files = FileManager.default
    func ignored(_ what: String, _ change: (Mac) throws -> Void) throws {
        let mac = try Mac()
        try mac.agent("fern")
        try #require(mac.finder.find().count == 1)
        try change(mac)
        #expect(mac.finder.find().isEmpty, "\(what)")
    }
    let name = "com.synthetics.worker.fern.plist"
    try ignored("group can write") { chmod($0.agents.appending(path: name).path, 0o620) }
    try ignored("others can write") { chmod($0.agents.appending(path: name).path, 0o602) }
    try ignored("folder") { chmod($0.agents.path, 0o777) }
    try ignored("hard link") {
        try files.linkItem(at: $0.agents.appending(path: name), to: $0.folder.appending(path: "second"))
    }
    try ignored("link") {
        let real = $0.folder.appending(path: "real.plist")
        try files.moveItem(at: $0.agents.appending(path: name), to: real)
        try files.createSymbolicLink(at: $0.agents.appending(path: name), withDestinationURL: real)
    }
    try ignored("unmarked") { try $0.agent("fern", marked: false) }
    try ignored("other label") { try $0.agent("fern", label: "com.synthetics.worker.ash") }
    try ignored("no package") { try $0.agent("fern", package: nil) }
    try ignored("two packages") { try $0.agent("fern", package: "/one:/two") }
    try ignored("relative package") { try $0.agent("fern", package: "one") }
    try ignored("relative python") { try $0.agent("fern", python: "python3") }
    try ignored("another module") {
        try $0.agent("fern", arguments: [$0.python, "-u", "-m", "other", "--home", $0.root + "/fern", "work"])
    }
    try ignored("no home") { try $0.agent("fern", arguments: [$0.python, "-u", "-m", "synthetics", "--home"]) }
    try ignored("deleted employee") { try files.removeItem(atPath: $0.root + "/fern") }
}

@Test func theSyntheticsDeskAlreadyUsesIsNotAskedAboutAgain() {
    let one = Installed(python: "/a", package: "/k", root: "/r", homes: ["fern"])
    let two = Installed(python: "/b", package: "/k", root: "/r", homes: ["ash"])
    let saved = { Connector.Setup(v: 1, python: $0, package: "/k", root: "/r", port: 1) }
    #expect(SetupFlow.candidates([one, two], saved: nil) == [one, two])
    #expect(SetupFlow.candidates([one, two], saved: saved("/b")) == [two])
    // Synthetics moved to another Python since: the old one may be out of date.
    #expect(SetupFlow.candidates([one, two], saved: saved("/old")) == [one, two])
    // Workers started by hand have no launch agent.
    #expect(SetupFlow.candidates([], saved: saved("/old")) == [Installed(python: "/old", package: "/k", root: "/r")])
}

@MainActor @Test func setUpShowsThePlanAndDoesExactlyThatOne() async throws {
    let mac = try Mac()
    try mac.agent("fern")
    let flow = mac.flow()
    #expect(flow.step == nil)
    await flow.open()
    let shown = try #require(plan(in: flow.step))
    #expect(shown.employees.map(\.name) == ["Fern"] && shown.human == "dana" && shown.can == ["read your direct chats"])
    let common = " --root=" + mac.root + " --app-folder=" + mac.app.path
    // Looking never applies.
    #expect(mac.calls == ["-m synthetics desk plan" + common])
    #expect(await flow.apply() == shown)
    #expect(flow.step == nil)
    #expect(mac.calls.last == "-m synthetics desk apply" + common + " --plan=" + id)
    // One click, one time.
    #expect(await flow.apply() == nil)
    #expect(mac.calls.count == 2)
}

@MainActor @Test func theOwnersChoicesGoIntoBothCommands() async throws {
    let mac = try Mac()
    try mac.agent("fern")
    try mac.answer(plan: refused("several_owners", unchanged: true, ["owners": ["dana", "-x"]]), status: 1)
    let flow = mac.flow()
    await flow.open()
    #expect(flow.step == .owner(["dana", "-x"]))
    try mac.answer(plan: planned())
    await flow.choose(owner: "-x")
    await flow.allowApprovals(false)
    #expect(await flow.apply() != nil)
    #expect(mac.calls.suffix(2).allSatisfy { $0.contains(" --human=-x --approvals=off") })
    #expect(mac.calls[1].contains(" --human=-x") && !mac.calls[1].contains("--approvals"))
    // Opened again, nothing is left of that choice.
    await flow.open()
    #expect(mac.calls.last?.contains("--human") == false && mac.calls.last?.contains("--approvals") == false)
}

@MainActor @Test func moreThanOneSyntheticsIsAsked() async throws {
    let mac = try Mac()
    try mac.agent("fern")
    try mac.agent("ash", python: "/nowhere/python")
    let flow = mac.flow()
    await flow.open()
    guard case .which(let found)? = flow.step else { Issue.record("not asked"); return }
    #expect(mac.calls.isEmpty)
    await flow.choose(try #require(found.first { $0.python == mac.python }))
    #expect(plan(in: flow.step) != nil)
}

@MainActor @Test func aChangedPlanIsShownAgainAndNeverApplied() async throws {
    let mac = try Mac()
    try mac.agent("fern")
    let flow = mac.flow()
    await flow.open()
    try mac.answer(plan: planned(["human": "eli"]), apply: refused("plan_changed", unchanged: true), applyStatus: 1)
    #expect(await flow.apply() == nil)
    guard case .plan(let plan, let note)? = flow.step else { Issue.record("no new plan"); return }
    #expect(plan.human == "eli" && note?.contains("nothing was done") == true)
    #expect(mac.calls.filter { $0.contains("desk apply") }.count == 1)
}

/// Only the engine's own word makes Desk say that nothing was changed.
@MainActor @Test func deskSaysWhatItKnowsAboutAFailedSetup() async throws {
    let unknown = "doesn’t know whether setup finished", partly = "Setup isn’t finished", nothing = "Nothing was changed"
    for (answer, status, words) in [
        (refused("busy", unchanged: true), 1, nothing), (refused("port_in_use", unchanged: false), 1, partly),
        (refused("start_refused", unchanged: false), 1, "Login Items"), (refused("new_code"), 1, partly),
        ("", 0, unknown), ("", 1, unknown), ("", 2, unknown), ("nonsense", 0, unknown), (finished, 1, unknown),
        (planned(), 0, unknown), (line(["v": 2, "done": ["employees": []]]), 0, unknown)] {
        let mac = try Mac()
        try mac.agent("fern")
        let flow = mac.flow()
        await flow.open()
        try mac.answer(plan: planned(), apply: answer, applyStatus: status)
        #expect(await flow.apply() == nil, "\(answer)")
        let text = try #require(stopped(flow.step), "\(answer)")
        #expect(text.contains(words), "\(answer): \(text)")
        #expect(text.contains(nothing) == (words == nothing), "\(answer): \(text)")
        #expect(!text.contains("synthetics desk") && !text.contains("Terminal"))
    }
}

@Test func aSetupThatHangsIsUnknown() async throws {
    let mac = try Mac()
    try mac.script("exec sleep 60")
    var command = mac.command()
    command.applyLimit = 1
    command.planLimit = 1
    let plan = try JSONDecoder().decode([String: SetupPlan].self,
        from: Data(planned().replacingOccurrences(of: ",\"v\":1", with: "").utf8))["plan"]!
    #expect(await command.apply(plan) == .unknown)
    #expect(await command.plan() == .unknown)
    try FileManager.default.removeItem(atPath: mac.python)
    #expect(await command.apply(plan) == .notStarted)
}

@MainActor @Test func anOldOrMissingSyntheticsIsExplained() async throws {
    let mac = try Mac()
    let flow = mac.flow()
    await flow.open()
    #expect(stopped(flow.step)?.contains("no employees") == true)
    try mac.agent("fern")
    try mac.answer(plan: "", status: 2)
    await flow.open()
    #expect(stopped(flow.step)?.contains("too old") == true)
    for (answer, status) in [("", 1), (planned(["id": "short"]), 0), (planned(["employees": []]), 0)] {
        try mac.answer(plan: answer, status: status)
        await flow.open()
        #expect(stopped(flow.step)?.contains("couldn’t get an answer") == true, "\(answer)")
    }
}

/// A list of a hundred employees is far longer than Connect's 4096 bytes.
@Test func aLongPlanIsReadWhole() async throws {
    let mac = try Mac()
    let many = (0..<400).map { ["id": "employee-\($0)", "name": "Employee \($0)", "home": "/r/e\($0)", "new": false] as [String: Any] }
    try mac.answer(plan: planned(["employees": many]))
    guard case .ok(let plan) = await mac.command().plan() else { Issue.record("not read"); return }
    #expect(plan.employees.count == 400)
}

@MainActor @Test func aClosedSheetStaysClosed() async throws {
    let mac = try Mac()
    try mac.agent("fern")
    try mac.script("sleep 1; printf '%s' '\(planned())'")
    let flow = mac.flow()
    let looking = Task { await flow.open() }
    while mac.calls.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    flow.close()
    await looking.value
    #expect(flow.step == nil)
}

@MainActor @Test func whoHasntStartedYetIsNamed() async throws {
    let mac = try Mac()
    try mac.agent("fern")
    let late = finished.replacingOccurrences(of: "\"started\":true", with: "\"started\":false")
    try mac.answer(plan: planned(), apply: late)
    let flow = mac.flow()
    await flow.open()
    #expect(await flow.apply() != nil)
    #expect(flow.step == .waiting(["Fern"]))
    flow.close()
    #expect(flow.step == nil)
}

@MainActor @Test func setupConnectsAndReplacesOnlyALoginItEnded() async {
    final class Count { var asked = 0; var ended = 0 }
    let count = Count()
    let desk = DeskSession(fetch: { @MainActor in
        count.asked += 1
        return ConnectCode(code: "abcde-fghjk-mnpqr-stuvw", port: 9898)
    }) { request in
        let path = request.url!.path
        if path == "/api/v1/disconnect" { count.ended += 1 }
        let body = path == "/pair" ? Data()
            : try ChatSample.load().read(path + (request.url!.query.map { "?" + $0 } ?? ""))
        return (body, HTTPURLResponse(url: request.url!, statusCode: path == "/pair" ? 303 : 200, httpVersion: nil,
            headerFields: ["Set-Cookie": "desk=" + String(repeating: "ab", count: 32)])!)
    }
    await desk.connect(afterSetup: false)
    #expect(desk.paired && count.asked == 1)
    await desk.connect(afterSetup: false)
    #expect(desk.paired && count.asked == 1) // The login still counts.
    await desk.connect(afterSetup: true)
    #expect(desk.paired && count.asked == 2 && count.ended == 0)
}

/// Found by Vesper: after a try that ended the login and failed, the next plan has nothing left to change.
@MainActor @Test func aLoginEndedByAFailedSetupIsNotCalledGood() async throws {
    let ending = planned(["first": false, "signs_out": true]), after = planned(["first": false, "changes": false])
    for (answer, status, lost) in [(refused("not_started", unchanged: false), 1, true), (refused("new_code"), 1, true),
                                   ("", 0, true), (refused("busy", unchanged: true), 1, false)] {
        let mac = try Mac()
        try mac.agent("fern")
        let flow = mac.flow()
        try mac.answer(plan: ending, apply: answer, applyStatus: status)
        await flow.open()
        #expect(await flow.apply() == nil)
        try mac.answer(plan: after)
        flow.close()
        await flow.open()
        #expect(plan(in: flow.step)?.signs_out == lost, "\(answer)")
        #expect(await flow.apply()?.signs_out == lost, "\(answer)")
        await flow.open() // Finished now, so it's over.
        #expect(plan(in: flow.step)?.signs_out == false)
    }
}

@MainActor @Test func aFailedSetupThatKeptTheLoginOrANewLoginLeavesNothingBehind() async throws {
    for (ends, connected) in [(false, false), (true, true)] {
        let mac = try Mac()
        try mac.agent("fern")
        let flow = mac.flow()
        try mac.answer(plan: planned(["first": false, "signs_out": ends]), apply: refused("not_started", unchanged: false), applyStatus: 1)
        await flow.open()
        #expect(await flow.apply() == nil)
        if connected { flow.connected() }
        try mac.answer(plan: planned(["first": false, "changes": false]))
        await flow.open()
        #expect(plan(in: flow.step)?.signs_out == false)
    }
}

@MainActor @Test func theSheetCannotCloseWhileSetupRuns() async throws {
    let mac = try Mac()
    try mac.agent("fern")
    try mac.script("[ \"$4\" = plan ] || sleep 1; if [ \"$4\" = plan ]; then printf '%s' '\(planned())'; else printf '%s' '\(finished)'; fi")
    let flow = mac.flow()
    await flow.open()
    let running = Task { await flow.apply() }
    while !flow.busy { await Task.yield() }
    flow.close()
    #expect(flow.busy)
    #expect(await running.value != nil)
}

/// Connecting right after setup waits for a read under way; otherwise it would silently not connect.
@MainActor @Test func connectingAfterSetupWaitsForARead() async throws {
    final class State { var asked = 0; var hold: CheckedContinuation<Void, Never>?; var held = false }
    let state = State()
    let desk = DeskSession(fetch: { @MainActor in
        state.asked += 1
        return ConnectCode(code: "abcde-fghjk-mnpqr-stuvw", port: 9898)
    }) { request in
        let path = request.url!.path
        if path == "/api/v1/inbox", !state.held {
            state.held = true
            await withCheckedContinuation { state.hold = $0 }
        }
        let body = path == "/pair" ? Data() : path == "/api/v1/inbox"
            ? Data(#"{"needs_you":[],"worth_noticing":[],"blockers":[],"you_could":[]}"#.utf8)
            : try ChatSample.load().read(path + (request.url!.query.map { "?" + $0 } ?? ""))
        return (body, HTTPURLResponse(url: request.url!, statusCode: path == "/pair" ? 303 : 200, httpVersion: nil,
            headerFields: ["Set-Cookie": "desk=" + String(repeating: "ab", count: 32)])!)
    }
    await desk.connect(afterSetup: false)
    let reading = Task { await desk.refresh() }
    while state.hold == nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(desk.busy)
    let connecting = Task { await desk.connect(afterSetup: true) }
    try await Task.sleep(for: .milliseconds(300))
    #expect(state.asked == 1)
    state.hold?.resume()
    await reading.value
    await connecting.value
    #expect(desk.paired && state.asked == 2)
}
