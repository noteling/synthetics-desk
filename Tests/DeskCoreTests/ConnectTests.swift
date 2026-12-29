import Foundation
import Testing
@testable import DeskCore

private let good = #"{"v":1,"port":9898,"code":"abcde-fghjk-mnpqr-stuvw"}"#

/// A setup folder whose "python" is a small script, so each test decides what the command does.
private final class Place {
    let folder: URL
    let file: URL
    init(_ script: String = "echo '" + good + "'", port: Int = 9898) throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "desk-" + UUID().uuidString)
        file = folder.appending(path: "connect.json")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let python = folder.appending(path: "python")
        try Data(("#!/bin/sh\n" + script + "\n").utf8).write(to: python)
        chmod(python.path, 0o700)
        try write(["v": 1, "python": python.path, "package": "/the/package", "root": folder.path, "port": port])
    }
    deinit { try? FileManager.default.removeItem(at: folder) }

    func write(_ value: [String: Any]) throws {
        try JSONSerialization.data(withJSONObject: value).write(to: file)
        chmod(file.path, 0o600)
    }
    func note(_ name: String) -> String? {
        try? String(contentsOf: folder.appending(path: name), encoding: .utf8)
    }
    var connector: Connector { Connector(folder: folder) }
}

/// `place` deletes its folder when it goes away, so whoever calls this keeps it until the command has ended.
private func failure(_ connector: Connector, in place: Place) async -> ConnectFailure? {
    do { _ = try await connector.fetch() } catch { return error as? ConnectFailure }
    return nil
}

@Test func connectReadsOneCodeFromThePipe() async throws {
    let place = try Place("""
    here=$(dirname "$0")
    echo "$@" > "$here/arguments"; pwd > "$here/where"; env > "$here/environment"
    echo noise >&2
    echo '\(good)'
    """)
    var connector = place.connector
    connector.environment = ["PATH": "/usr/bin:/bin", "SYNTHETICS_SESSION_RUN": "run-1", "PYTHONHOME": "/bad",
                             "PYTHONPATH": "/bad"]
    #expect(try await connector.fetch() == ConnectCode(code: "abcde-fghjk-mnpqr-stuvw", port: 9898))
    #expect(place.note("arguments") == "-m synthetics desk connect --root " + place.folder.path + "\n")
    #expect(place.note("where") == "/\n")
    let environment = try #require(place.note("environment")).split(separator: "\n")
    // The command refuses an employee's session by this variable: dropping it would get around that.
    #expect(environment.contains("SYNTHETICS_SESSION_RUN=run-1"))
    #expect(environment.contains("PYTHONPATH=/the/package"))
    #expect(!environment.contains { $0.hasPrefix("PYTHONHOME") })
}

@Test func onlyAFileThatNobodyElseCanWriteChoosesTheCommand() async throws {
    func refused(_ change: (Place) throws -> Void) async throws {
        let place = try Place("touch \"$(dirname \"$0\")/ran\"; echo '" + good + "'")
        try change(place)
        #expect(await failure(place.connector, in: place) == .setup)
        #expect(place.note("ran") == nil)
    }
    let files = FileManager.default
    try await refused { try files.removeItem(at: $0.file) }
    try await refused { chmod($0.file.path, 0o620) }
    try await refused { chmod($0.file.path, 0o602) }
    try await refused { chmod($0.folder.path, 0o770) }
    try await refused { try files.linkItem(at: $0.file, to: $0.folder.appending(path: "second")) }
    try await refused {
        let real = $0.folder.appending(path: "real.json")
        try files.moveItem(at: $0.file, to: real)
        try files.createSymbolicLink(at: $0.file, withDestinationURL: real)
    }
    try await refused {
        try files.removeItem(at: $0.file)
        mkfifo($0.file.path, 0o600)
    }
    try await refused {
        try Data(repeating: 32, count: Connector.most + 1).write(to: $0.file)
        chmod($0.file.path, 0o600)
    }
    for (key, value) in [("port", 0), ("port", 65536), ("port", "9898"), ("v", 2), ("python", "python3"),
                         ("package", "relative"), ("root", "")] as [(String, Any)] {
        try await refused { place in
            let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: place.file))
            var setup = try #require(saved as? [String: Any])
            setup[key] = value
            try place.write(setup)
        }
    }
    // Python moved in an upgrade.
    try await refused { try files.removeItem(at: $0.folder.appending(path: "python")) }

    let place = try Place()
    let link = files.temporaryDirectory.appending(path: "desk-link-" + UUID().uuidString)
    try files.createSymbolicLink(at: link, withDestinationURL: place.folder)
    defer { try? files.removeItem(at: link) }
    #expect(await failure(Connector(folder: link), in: place) == .setup)
}

@Test func onlyTheExactAnswerCounts() async throws {
    for script in ["exit 0", "echo '" + good + "'; exit 1", "echo '" + good + "'; kill -9 $$",
                   "echo hello", "echo '" + good + "'; echo '" + good + "'",
                   #"echo '{"v":1,"port":9898,"code":"abcde-fghjk-mnpqr-stuvw","more":1}'"#,
                   #"echo '{"v":2,"port":9898,"code":"abcde-fghjk-mnpqr-stuvw"}'"#,
                   #"echo '{"v":1,"port":9899,"code":"abcde-fghjk-mnpqr-stuvw"}'"#,
                   #"echo '{"v":1,"port":9898,"code":"abcde"}'"#] {
        let place = try Place(script)
        #expect(await failure(place.connector, in: place) == .command, "\(script)")
    }
}

@Test func aCommandThatHangsOrNeverStopsWritingIsEnded() async throws {
    for script in ["exec sleep 60", "trap '' TERM; n=0; while [ $n -lt 300 ]; do sleep 0.1; n=$((n+1)); done", "exec yes",
                   "echo '" + good + "'; exec >&-; exec sleep 60"] {
        let place = try Place("echo $$ > \"$(dirname \"$0\")/pid\"\n" + script)
        var connector = place.connector
        connector.limit = 3 // Long enough for a busy Mac to start the script, which then says its pid.
        let started = Date.now
        #expect(await failure(connector, in: place) == .command, "\(script)")
        #expect(Date.now.timeIntervalSince(started) < 12)
        let pid = try #require(place.note("pid").flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) })
        var tries = 0
        while kill(pid, 0) == 0, tries < 100 { tries += 1; usleep(20_000) }
        #expect(kill(pid, 0) != 0, "\(script)")
    }
}

@Test func aFloodIsCutOffLongBeforeTheTimeLimit() async throws {
    let place = try Place("exec yes")
    var connector = place.connector
    connector.limit = 30
    let started = Date.now
    #expect(await failure(connector, in: place) == .command)
    #expect(Date.now.timeIntervalSince(started) < 10)
}

private let cookie = "desk=" + String(repeating: "ab", count: 32)

@MainActor private final class Store: SessionStore {
    var saved: SavedSession?
    func load() throws -> SavedSession? { saved }
    func save(_ session: SavedSession) throws { saved = session }
    func update(_ session: SavedSession) throws { if saved != nil { saved = session } }
    func remove() throws { saved = nil }
}

private actor Codes {
    private(set) var asked = 0
    func next() -> ConnectCode { asked += 1; return ConnectCode(code: "abcde-fghjk-mnpqr-stuvw", port: 9898) }
}

@MainActor private final class Desk {
    let store = Store(), codes = Codes()
    var status = 200
    var requests = [URLRequest]()
    func open() -> DeskSession {
        DeskSession(store: store, fetch: { [codes] in await codes.next() }) { [self] request in
            requests.append(request)
            let path = request.url!.path
            let code = path == "/pair" ? 303 : path == "/api/v1/disconnect" ? 200 : status
            let body = code == 200 && path != "/api/v1/disconnect"
                ? try ChatSample.load().read(path + (request.url!.query.map { "?" + $0 } ?? "")) : Data()
            return (body, HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil,
                                          headerFields: ["Set-Cookie": cookie + "; HttpOnly"])!)
        }
    }
}

@MainActor @Test func oneClickConnectsAndStaysConnected() async {
    let server = Desk(), desk = server.open()
    await desk.resume()
    #expect(!desk.paired)
    #expect(await server.codes.asked == 0)
    await desk.connect()
    #expect(desk.paired && desk.chat != nil && desk.message == nil)
    #expect(server.requests.first?.httpBody == Data("code=abcde%2Dfghjk%2Dmnpqr%2Dstuvw&keep=1".utf8))
    #expect(server.requests.allSatisfy { $0.url?.port == 9898 && $0.url?.query?.contains("abcde") != true })
    let again = server.open()
    await again.resume()
    #expect(again.paired)
    #expect(await server.codes.asked == 1)
}

@MainActor @Test func deskNeverReconnectsWithoutAClick() async {
    let server = Desk(), desk = server.open()
    await desk.connect()
    desk.disconnect()
    await desk.ending?.value
    // Quit and open again, with everything a running window asks for by itself.
    let reopened = server.open()
    await reopened.resume()
    await reopened.pollChat()
    await reopened.pollPins()
    await reopened.pollPeople()
    await reopened.refresh()
    #expect(!reopened.paired && reopened.placeholder == "Connect Desk to your employees")
    #expect(await server.codes.asked == 1)

    await reopened.connect()
    #expect(reopened.paired)
    server.status = 401
    await reopened.pollChat()
    await reopened.pollPins()
    #expect(!reopened.paired && reopened.message == "Your Desk session ended. Choose Connect to use Desk again.")
    #expect(await server.codes.asked == 2)
}

@MainActor @Test func anEndedSessionWaitsForAClick() async throws {
    let polls: [(String, @MainActor (DeskSession) async -> Void)] = [
        ("chat", { await $0.pollChat() }), ("people", { await $0.pollPeople() }),
        ("requests", { await $0.pollPins() }), ("refresh", { await $0.refresh() })]
    for (name, poll) in polls {
        let server = Desk(), desk = server.open()
        await desk.connect()
        #expect(desk.paired, "\(name)")
        server.status = 401
        await poll(desk)
        server.status = 200
        // Time for a reconnect that something started on the side.
        try await Task.sleep(for: .milliseconds(200))
        #expect(!desk.paired && desk.message == "Your Desk session ended. Choose Connect to use Desk again.", "\(name)")
        #expect(await server.codes.asked == 1, "\(name)")
    }
}

@MainActor @Test func aFailedConnectSaysWhatToDo() async {
    for error in [ConnectFailure.setup, .command] {
        let desk = DeskSession(fetch: { throw error }) { _ in
            Issue.record("Nothing may be sent without a code")
            throw URLError(.badURL)
        }
        await desk.connect()
        #expect(!desk.paired && !desk.busy && desk.message == error.description)
        #expect(desk.message?.contains("Choose Set Up") == true && desk.message?.contains("Terminal") == false)
    }
}
