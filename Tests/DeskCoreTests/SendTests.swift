import Foundation
import Testing
@testable import DeskCore

@MainActor private final class Wire {
    let cookie = "desk=" + String(repeating: "ab", count: 32)
    var status = 200
    var receipt = #"{"thread":"t","id":"m","receipt":"accepted"}"#
    var authStatus = 200
    var calls = [URLRequest]()
    lazy var desk: DeskSession = DeskSession { [weak self] request in
        guard let self else { throw CancellationError() }
        func reply(_ code: Int, _ body: String) -> (Data, HTTPURLResponse) {
            (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: code,
                httpVersion: nil, headerFields: ["Set-Cookie": self.cookie])!)
        }
        switch request.url?.path {
        case "/pair": return reply(303, "")
        case "/api/v1/inbox": return reply(200, #"{"needs_you":[],"worth_noticing":[],"blockers":[],"you_could":[]}"#)
        default:
            calls.append(request)
            #expect(self.desk.outgoing?.state == .pending)
            if request.httpMethod == "GET" {
                return reply(authStatus, #"{"nonce":"n\#(calls.count)","token":"k"}"#)
            }
            if status == 0 { throw URLError(.timedOut) }
            return reply(status, receipt)
        }
    }
}

@MainActor @Test func chatSendRetry() async throws {
    let wire = Wire(), text = "  👋\n"
    let desk = wire.desk
    await desk.pair("sample", port: "9876")
    wire.status = 503
    await desk.sendChat(employee: "e", thread: nil, text: text)
    let first = try #require(desk.outgoing)
    #expect(first.state == .unconfirmed)
    await desk.sendChat(employee: "e", thread: nil, text: "other")
    wire.status = 200
    await desk.retryChat()
    #expect(desk.outgoing == nil)
    await desk.retryChat()
    #expect(wire.calls.map(\.httpMethod) == ["GET","POST","GET","POST"])
    for (i, request) in wire.calls.enumerated() {
        let origin = "http://127.0.0.1:9876"
        #expect(request.url?.absoluteString == origin + "/api/v1/chat/e/send")
        #expect(request.value(forHTTPHeaderField: "Cookie") == wire.cookie)
        if i % 2 == 0 { continue }
        #expect(request.value(forHTTPHeaderField: "Origin") == origin)
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try #require(request.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json.count == 5 && json["thread"] is NSNull)
        #expect(json["nonce"] as? String == "n\(i)")
        #expect(json["token"] as? String == "k")
        #expect(json["request_id"] as? String == first.id.uuidString)
        #expect(json["text"] as? String == text)
    }
    desk.dismissChat(first.id)
    #expect(desk.outgoing == nil)
    wire.status = 503
    await desk.sendChat(employee: "e", thread: nil, text: "next")
    desk.dismissChat(first.id)
    #expect(desk.outgoing != nil)
    desk.disconnect()
    #expect(desk.outgoing == nil)
}

@MainActor @Test func chatBoundaries() async throws {
    let wire = Wire(), limit = String(repeating: "é", count: 4096)
    let desk = wire.desk
    await desk.sendChat(employee: "e", thread: nil, text: "a")
    await desk.pair("sample")
    for text in ["", " \n", "x\0y", limit+"x"] {
        await desk.sendChat(employee: "e", thread: nil, text: text)
    }
    await desk.sendChat(employee: "../", thread: nil, text: "x")
    await desk.sendChat(employee: "e", thread: "?", text: "x")
    #expect(wire.calls.isEmpty)
    await desk.sendChat(employee: "e", thread: "t", text: limit)
    #expect(desk.outgoing == nil)
    let body = try #require(wire.calls.last?.httpBody)
    let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: String])
    #expect(json["thread"] == "t")
}

@MainActor @Test func chatUncertainty() async {
    for body in ["{}", #"{"thread":"other","id":"m","receipt":"accepted"}"#,
                 #"{"thread":"t","id":"?","receipt":"accepted"}"#,
                 #"{"thread":"t","id":"m","receipt":"delivered"}"#] {
        let wire = Wire()
        wire.receipt = body
        await wire.desk.pair("sample")
        await wire.desk.sendChat(employee: "e", thread: "t", text: "x")
        #expect(wire.desk.outgoing?.state == .unconfirmed)
        wire.status = 0
        await wire.desk.retryChat()
        #expect(wire.desk.outgoing?.state == .unconfirmed)
        wire.authStatus = 403
        await wire.desk.retryChat()
        #expect(wire.desk.outgoing?.state == .unconfirmed)
        #expect(wire.calls.count == 5)
    }
}

@MainActor @Test func chatRefusal() async {
    for auth in [true,false] {
        for code in [400,401,403,404,409] {
            let wire = Wire()
            if auth { wire.authStatus = code } else { wire.status = code }
            await wire.desk.pair("sample")
            await wire.desk.sendChat(employee: "e", thread: "t", text: "x")
            if code == 401 {
                #expect(!wire.desk.paired && wire.desk.outgoing == nil && wire.desk.inbox == nil)
            } else {
                #expect(wire.desk.outgoing?.state == .rejected(code))
            }
            await wire.desk.retryChat()
            #expect(wire.calls.count == (auth ? 1 : 2))
        }
    }
}
