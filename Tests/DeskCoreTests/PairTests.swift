import Foundation
import Testing
@testable import DeskCore

private let origin = "http://127.0.0.1:8766"
private let cookie = "desk=" + String(repeating: "ab", count: 32)
private let inbox = Data(#"{"needs_you":[],"worth_noticing":[],"blockers":[],"you_could":[]}"#.utf8)

private func response(_ request: URLRequest, _ status: Int, _ header: String = cookie,
                      url: String? = nil) -> HTTPURLResponse {
    HTTPURLResponse(url: url.flatMap(URL.init(string:)) ?? request.url!, statusCode: status,
                    httpVersion: nil, headerFields: ["Set-Cookie": header])!
}

@MainActor @Test func pairAndRefresh() async {
    var requests = [URLRequest]()
    let desk = DeskSession { request in
        requests.append(request)
        if requests.count == 1 {
            return (Data(), response(request, 303, cookie + "; HttpOnly; SameSite=Strict; Path=/; Max-Age=43200"))
        }
        return (inbox, response(request, requests.count == 2 ? 200 : 401))
    }
    await desk.refresh()
    #expect(requests.isEmpty)
    await desk.pair("a+b& c")
    #expect(desk.inbox != nil)
    #expect(desk.paired)
    guard requests.count == 2 else { Issue.record("expected pair then inbox"); return }
    let post = requests[0], get = requests[1]
    #expect(post.url?.absoluteString == origin + "/pair")
    #expect(post.httpMethod == "POST")
    #expect(post.value(forHTTPHeaderField: "Origin") == origin)
    #expect(post.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
    #expect(post.httpBody == Data("code=a%2Bb%26%20c&keep=1".utf8))
    #expect(post.value(forHTTPHeaderField: "Cookie") == nil)
    #expect(get.url?.absoluteString == origin + "/api/v1/inbox")
    #expect(get.httpMethod == "GET")
    #expect(get.value(forHTTPHeaderField: "Cookie") == cookie)
    await desk.refresh()
    #expect(!desk.paired)
    #expect(desk.inbox == nil)
    await desk.refresh()
    #expect(requests.count == 3)
    #expect(desk.message == "Your Desk session ended. Choose Connect to use Desk again.")
}

@MainActor @Test func rejectBadPair() async {
    for (status, header, url) in [(200, cookie, origin), (303, "other=" + cookie, origin),
                                  (303, "desk=bad", origin), (303, "desk=" + String(repeating: "g", count: 64), origin),
                                  (303, "fake=" + String(repeating: "b", count: 64), origin), (303, cookie, origin + "0")] {
        var count = 0
        let desk = DeskSession { request in
            count += 1
            return (inbox, response(request, status, header, url: url + "/pair"))
        }
        await desk.pair("sample")
        #expect(count == 1)
        #expect(!desk.paired)
        #expect(desk.message != nil)
    }
}

@MainActor @Test func transientFailureAndDisconnect() async {
    var count = 0
    let desk = DeskSession { request in
        count += 1
        if count == 1 { return (Data(), response(request, 303)) }
        if count == 2 { throw URLError(.timedOut) }
        return (inbox, response(request, 200))
    }
    await desk.pair("sample")
    #expect(desk.paired)
    #expect(desk.message != nil)
    await desk.refresh()
    #expect(desk.inbox != nil)
    #expect(desk.message == nil)
    desk.disconnect()
    await desk.refresh()
    #expect(desk.inbox == nil)
    #expect(!desk.paired)
    #expect(count == 3)
}

@Test func isolatedTransport() async {
    let config = DeskTransport.configuration()
    #expect(config.httpCookieStorage == nil)
    #expect(!config.httpShouldSetCookies)
    #expect(config.urlCredentialStorage == nil)
    #expect(config.urlCache == nil)
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let request = URLRequest(url: URL(string: origin + "/pair")!)
    let task = session.dataTask(with: request) // never resumed
    for target in [origin + "/", origin + "0/"] {
        let next: URLRequest? = await withCheckedContinuation { continuation in
            DeskTransport().urlSession(session, task: task,
                willPerformHTTPRedirection: response(request, 303),
                newRequest: URLRequest(url: URL(string: target)!)) { continuation.resume(returning: $0) }
        }
        #expect(next == nil)
    }
}

@MainActor @Test func rejectUnexpectedInbox() async {
    for (status, url) in [(303, origin), (200, origin + "0")] {
        let desk = DeskSession { request in
            if request.httpMethod == "POST" { return (Data(), response(request, 303)) }
            return (inbox, response(request, status, url: url + "/api/v1/inbox"))
        }
        await desk.pair("sample")
        #expect(desk.inbox == nil)
        #expect(desk.message != nil)
    }
}

@MainActor @Test func firstRunRecovery() async {
    var count = 0
    var session: DeskSession?
    let desk = DeskSession { request in
        if request.url!.path == "/api/v1/disconnect" { return (Data(), response(request, 200)) }
        count += 1
        if count == 1 { return (Data(), response(request, 303)) }
        #expect(session?.placeholder == "Loading inbox…")
        if count == 2 { throw URLError(.timedOut) }
        return (inbox, response(request, 200))
    }
    session = desk
    #expect(desk.placeholder == "Connect Desk to your employees")
    #expect(!desk.paired && desk.inbox == nil && count == 0)
    await desk.pair("code")
    #expect(desk.placeholder == "Inbox unavailable")
    #expect(desk.message == "The Desk service isn’t answering. Choose Refresh. If that doesn’t help, run “synthetics desk setup” in Terminal.")
    await desk.refresh()
    #expect(desk.placeholder == "You’re all caught up")
    #expect(desk.message == nil)
    desk.disconnect()
    #expect(desk.placeholder == "Connect Desk to your employees")
    session = nil
}

@MainActor @Test func portValidationAndRecovery() async {
    var calls = [URLRequest]()
    let desk = DeskSession { request in
        calls.append(request)
        throw URLError(.cannotConnectToHost)
    }
    for bad in ["", "-1", "0", "+1", "65536", "１２", "80@host", "81/path"] {
        await desk.pair("code", port: bad)
        #expect(desk.message == "Enter a port from 1 to 65535.")
    }
    #expect(calls.isEmpty)
    for port in ["1", "65535"] {
        await desk.pair("code", port: port)
        #expect(calls.last?.url?.absoluteString == "http://127.0.0.1:" + port + "/pair")
        #expect(desk.message == "The Desk service isn’t answering. In Terminal, run “synthetics desk setup”, then choose Connect again.")
    }
}

@MainActor @Test func teamWithoutInboxItems() async {
    let body = Data(#"{"team":[{"employee_id":"a","employee":"Alex","state":"working"}],"needs_you":[],"worth_noticing":[],"blockers":[],"you_could":[]}"#.utf8)
    let desk = DeskSession { request in
        if request.httpMethod == "POST" { return (Data(), response(request, 303)) }
        return (body, response(request, 200))
    }
    await desk.pair("code")
    #expect(desk.placeholder == nil)
}

@MainActor @Test func adminPartialFeed() async throws {
    let partial = Data(#"{"questions_incomplete":true,"needs_you":[],"worth_noticing":[],"blockers":[],"you_could":[]}"#.utf8)
    var calls = 0
    let desk = DeskSession { request in
        calls += 1
        if calls == 1 { return (Data(), response(request, 303)) }
        return (partial, response(request, 200))
    }
    await desk.pair("code")
    #expect(desk.placeholder == nil)
    #expect(desk.inbox?.questionsIncomplete == true)
}
