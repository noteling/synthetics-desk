import Foundation
import Testing
@testable import DeskCore

/// A service with one tab, "Site access", for Cedar and Alder.
@MainActor private final class Service {
    static let site = #"{"type":"object","fields":[{"name":"site","node":{"type":"string","label":"Site","value":"%"}},{"name":"access","node":{"type":"string","value":"read","choices":["read","write"]}}]}"#
    static func form(_ sites: [String], version: String = "v1", extra: String = "") -> String {
        let rows = sites.map { site.replacingOccurrences(of: "%", with: $0) }.joined(separator: ",")
        let blank = site.replacingOccurrences(of: "%", with: "")
        return """
        {"tab":"sites","home":"cedar","file":"/h/cedar/sites.json","version":"\(version)","nonce":"n","token":"t"\(extra),
         "form":{"type":"object","fields":[
           {"name":"sites","node":{"type":"array","label":"Sites","items":[\(rows)],"row":\(blank)}},
           {"name":"note","node":{"type":"string","value":"","state":"absent"}},
           {"name":"loud","node":{"type":"boolean","value":false,"state":"absent"}},
           {"name":"max","node":{"type":"number","value":"1.50"}}]}}
        """
    }

    var index = (200, #"{"tabs":[{"id":"sites","name":"Site access"}],"homes":[{"home":"alder","employee_id":"a","employee":"Alder"},{"home":"cedar","employee_id":"c","employee":"Cedar"}]}"#)
    var file = (200, Service.form(["wiki"]))
    /// What each save gets, or nil for a lost connection.
    var answers = [(Int, String)?]()
    var paths = [String](), limits = [TimeInterval](), posts = [[String: Any]]()
    lazy var desk = DeskSession { [weak self] in
        guard let self else { throw CancellationError() }
        return try self.handle($0)
    }

    private func handle(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        func reply(_ code: Int, _ body: String) -> (Data, HTTPURLResponse) {
            (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil,
                headerFields: ["Set-Cookie": "desk=" + String(repeating: "a", count: 64)])!)
        }
        let path = request.url!.path
        if path == "/pair" { return reply(303, "") }
        guard path.hasPrefix("/api/v1/settings") else {
            return reply(200, #"{"needs_you":[],"worth_noticing":[],"blockers":[],"you_could":[]}"#)
        }
        paths.append((request.httpMethod ?? "GET") + " " + path)
        if path == "/api/v1/settings" { return reply(index.0, index.1) }
        guard request.httpMethod == "POST" else { return reply(file.0, file.1) }
        #expect(request.value(forHTTPHeaderField: "Origin") == "http://127.0.0.1:8766")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        limits.append(DeskTransport.configuration(for: request).timeoutIntervalForRequest)
        posts.append(try #require(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any]))
        guard let answer = answers.removeFirst() else { throw URLError(.networkConnectionLost) }
        return reply(answer.0, answer.1)
    }

    func open() async {
        await desk.pair("code")
        await desk.loadSettings()
        await desk.openSettings(.init(tab: "sites", home: "cedar"))
    }

    /// The submitted value of one field at the top of the form.
    func sent(_ name: String, _ index: Int = 0) throws -> [String: Any] {
        let form = try #require(posts[index]["form"] as? [String: Any])
        let fields = try #require(form["fields"] as? [[String: Any]])
        return try #require(fields.first { $0["name"] as? String == name }?["node"] as? [String: Any])
    }

    func addSite(_ name: String) {
        desk.settings.root?.fields[0].node.add()
        let last = (desk.settings.root?.fields[0].node.items.count ?? 0) - 1
        desk.settings.root?.fields[0].node.items[last].fields[0].node.value = name
    }
}

@MainActor @Test func settingsListTabsAndPeople() async {
    let service = Service(), desk = service.desk
    #expect(!desk.settings.visible)
    await service.open()
    #expect(desk.settings.visible && desk.settings.tabs.map(\.name) == ["Site access"])
    #expect(desk.settings.homes.map(\.employee) == ["Alder", "Cedar"])
    #expect(service.paths == ["GET /api/v1/settings", "GET /api/v1/settings/sites/cedar"])
    #expect(desk.settings.file == "/h/cedar/sites.json" && !desk.settings.changed)
}

/// An older service answers 404. Desk then looks as it did, and doesn't keep asking.
@MainActor @Test(arguments: [(404, #"{"error":"not_open"}"#), (200, #"{"tabs":[],"homes":[]}"#)])
func noTabsNoSettings(_ index: (Int, String)) async {
    let service = Service(), desk = service.desk
    service.index = index
    await desk.pair("code")
    await desk.loadSettings()
    #expect(desk.settings.known && !desk.settings.visible)
}

@MainActor @Test func aWrongDeploymentFileIsExplained() async {
    let service = Service(), desk = service.desk
    service.index = (200, #"{"tabs":[],"homes":[],"error":"Settings tabs are off: tab 1: name is missing."}"#)
    await desk.pair("code")
    await desk.loadSettings()
    #expect(desk.settings.visible && desk.settings.error == "Settings tabs are off: tab 1: name is missing.")
}

@MainActor @Test func aServiceThatDoesntAnswerIsAskedAgain() async {
    let service = Service(), desk = service.desk
    service.index = (503, "")
    await desk.pair("code")
    await desk.loadSettings()
    #expect(!desk.settings.known)
}

@MainActor @Test func savingSendsTheWholeFormAndShowsWhatWasSaved() async throws {
    let service = Service(), desk = service.desk
    await service.open()
    service.addSite("https://docs/x")
    #expect(desk.settings.changed)
    service.answers = [(200, Service.form(["wiki", "docs"], version: "v2", extra: #","receipt":"saved","rewritten":true"#))]
    await desk.saveSettings()
    let post = try #require(service.posts.first)
    #expect(Set(post.keys) == ["nonce", "token", "version", "form"] && post["version"] as? String == "v1")
    let items = try #require(try service.sent("sites")["items"] as? [[String: Any]])
    #expect(items.count == 2)
    #expect(try service.sent("max")["value"] as? String == "1.50")
    // Untouched fields keep their state, so the service leaves them out of the file.
    #expect(try service.sent("note")["state"] as? String == "absent")
    #expect(try service.sent("loud")["state"] as? String == "absent")
    #expect(service.limits == [45]) // the deployment's check may take 30 seconds
    #expect(desk.settings.notice == .saved(changed: true) && !desk.settings.changed)
    #expect(desk.settings.root?.fields[0].node.items.last?.fields[0].node.value == "docs")
    // The next save starts from the new version.
    desk.settings.root?.fields[0].node.items.removeLast()
    service.answers = [(200, Service.form(["wiki"], version: "v3", extra: #","receipt":"saved","rewritten":false"#))]
    await desk.saveSettings()
    #expect(service.posts.last?["version"] as? String == "v2" && desk.settings.notice == .saved(changed: false))
}

@MainActor @Test func aRejectionShowsTheHooksWordsAndKeepsTheEdits() async {
    let service = Service(), desk = service.desk
    await service.open()
    service.addSite("news")
    service.answers = [(422, #"{"error":"rejected","message":"news doesn't use the company sign-in."}"#)]
    await desk.saveSettings()
    #expect(desk.settings.notice == .refused("news doesn't use the company sign-in."))
    #expect(desk.settings.changed && desk.settings.root?.fields[0].node.items.count == 2)
    desk.undoSettings()
    #expect(!desk.settings.changed && desk.settings.notice == nil)
}

@MainActor @Test func settingsNeverGuessWhetherTheyWereSaved() async {
    let unknown: [(Int, String)?] = [nil, (500, ""), (200, "{}"), (200, Service.form(["wiki"]))]
    for answer in unknown {
        let service = Service(), desk = service.desk
        await service.open()
        service.addSite("docs")
        service.answers = [answer]
        await desk.saveSettings()
        #expect(desk.settings.notice == .reload(DeskSession.settingsLost))
        #expect(service.posts.count == 1 && !desk.settings.busy)
    }
}

/// After a lost reply, a second save or an undo would say something about the file that Desk doesn't know.
@MainActor @Test func afterALostReplyOnlyLoadingHelps() async {
    let service = Service(), desk = service.desk
    let lost = SettingsBoard.Notice.reload(DeskSession.settingsLost)
    await service.open()
    service.addSite("docs")
    service.answers = [nil, (422, #"{"error":"rejected","message":"Nothing was saved."}"#)]
    await desk.saveSettings()
    await desk.saveSettings()
    #expect(service.posts.count == 1 && desk.settings.notice == lost)
    desk.undoSettings()
    #expect(desk.settings.changed && desk.settings.notice == lost)
    // Loading fails: still not known.
    let place = SettingsBoard.Place(tab: "sites", home: "cedar"), file = service.file
    service.file = (503, "")
    await desk.openSettings(place)
    #expect(desk.settings.notice == lost && desk.settings.trouble == DeskSession.settingsUnread)
    service.file = file
    await desk.openSettings(place)
    #expect(desk.settings.notice == nil && desk.settings.root != nil && !desk.settings.changed)
    // And from there it saves again.
    service.addSite("docs")
    service.answers = [(200, Service.form(["wiki", "docs"], version: "v2", extra: #","receipt":"saved","rewritten":false"#))]
    await desk.saveSettings()
    #expect(desk.settings.notice == .saved(changed: false))
}

@MainActor @Test func anotherFileHasNoOldNotice() async {
    let service = Service(), desk = service.desk
    await service.open()
    service.addSite("docs")
    service.answers = [nil]
    await desk.saveSettings()
    service.file = (503, "")
    await desk.openSettings(.init(tab: "sites", home: "alder"))
    #expect(desk.settings.notice == nil && desk.settings.trouble == DeskSession.settingsUnread)
}

@MainActor @Test func aChangedFileMustBeLoadedAgain() async {
    let service = Service(), desk = service.desk
    await service.open()
    service.addSite("docs")
    service.answers = [(409, #"{"error":"changed","message":"This file changed after you opened it."}"#)]
    await desk.saveSettings()
    #expect(desk.settings.notice == .reload("This file changed after you opened it."))
    desk.undoSettings()
    #expect(desk.settings.changed)  // the content before his edits isn't the file any more either
    await desk.openSettings(.init(tab: "sites", home: "cedar"))
    #expect(desk.settings.notice == nil && !desk.settings.changed)
}

@MainActor @Test func anEmptyNewRowIsntSent() async {
    let service = Service(), desk = service.desk
    await service.open()
    desk.settings.root?.fields[0].node.add()
    await desk.saveSettings()
    #expect(service.posts.isEmpty && desk.settings.notice == .refused("Fill in the new row or remove it."))
}

@MainActor @Test func aFileDeskCantShow() async {
    let service = Service(), desk = service.desk
    service.file = (422, #"{"error":"no_file","message":"This file doesn’t exist yet."}"#)
    await service.open()
    #expect(desk.settings.trouble == "This file doesn’t exist yet." && desk.settings.root == nil && !desk.settings.busy)
    service.file = (200, #"{"file":"f","version":"v","nonce":"n","token":"t","form":{"type":"map"}}"#)
    await desk.openSettings(.init(tab: "sites", home: "cedar"))
    #expect(desk.settings.trouble == "This Desk is too old to show this file. Update Desk.")
}

@MainActor @Test func anEndedSessionClearsSettings() async {
    let service = Service(), desk = service.desk
    await service.open()
    service.addSite("docs")
    service.answers = [(401, "{}")]
    await desk.saveSettings()
    #expect(!desk.paired && desk.settings.tabs.isEmpty && desk.settings.root == nil)
}

@Test func aFieldCanBeFilledInAndTakenOutAgain() throws {
    func node(_ json: String) throws -> SettingNode { try JSONDecoder().decode(SettingNode.self, from: Data(json.utf8)) }
    var text = try node(#"{"type":"string","value":"","state":"absent"}"#)
    let before = text
    text.value = "x"
    #expect(text.isSet && !text.matches(before))
    text.value = ""
    #expect(!text.isSet && text.matches(before))
    var written = try node(#"{"type":"string","value":"x"}"#)
    written.value = ""
    #expect(written.isSet) // it was in the file, so it stays there, empty
    var flag = try node(#"{"type":"boolean","value":false,"state":"null"}"#)
    flag.on = false
    #expect(flag.isSet)
}

@Test func newRowsAreSeparate() throws {
    var list = try JSONDecoder().decode(SettingNode.self, from: Data("""
    {"type":"array","items":[],"row":{"type":"object","fields":[{"name":"a","node":{"type":"string","value":""}}]}}
    """.utf8))
    list.add()
    list.add()
    list.items[0].fields[0].node.value = "one"
    #expect(Set(list.items.map(\.id)).count == 2 && Set(list.items.map { $0.fields[0].id }).count == 2)
    #expect(list.items.map { $0.fields[0].node.value } == ["one", ""] && list.hasEmptyRow)
    list.remove(list.items[1].id)
    #expect(list.items.count == 1 && !list.hasEmptyRow)
    let locked = try JSONDecoder().decode(SettingNode.self, from: Data(#"{"type":"array","items":[],"read_only":true,"row":{"type":"string","value":""}}"#.utf8))
    #expect(!locked.canAdd)
}

@Test func onlyANamedLimitChangesTheTimeout() {
    var request = URLRequest(url: URL(string: "http://127.0.0.1:8766/")!)
    #expect(DeskTransport.configuration(for: request).timeoutIntervalForRequest == 15)
    request.timeoutInterval = 45
    #expect(DeskTransport.configuration(for: request).timeoutIntervalForRequest == 45)
}
