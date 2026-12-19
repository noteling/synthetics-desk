import Foundation
import Testing
@testable import DeskCore

@MainActor @Test(arguments: [200, 401, 404, 500, 201])
func displayReceipt(status: Int) async throws {
    @MainActor final class State {
        var requests = [URLRequest]()
        var timelines = 0
    }
    let state = State()
    let desk = DeskSession { request in
        let url = request.url!
        let pair = url.path == "/pair"
        let display = url.path == "/api/v1/chat/fern/display"
        let post = request.httpMethod == "POST"
        let response = HTTPURLResponse(url: url, statusCode: pair ? 303 : display && post ? status : 200,
            httpVersion: nil, headerFields: ["Set-Cookie": "desk=" + String(repeating: "aa", count: 32)])!
        if pair { return (Data(), response) }
        if display {
            state.requests.append(request)
            let json = post ? #"{"id":"b","receipt":"delivered"}"# : #"{"nonce":"n","token":"t"}"#
            return (Data(json.utf8), response)
        }
        if url.path == "/api/v1/inbox" {
            return (Data(#"{"needs_you":[],"worth_noticing":[],"blockers":[],"you_could":[]}"#.utf8), response)
        }
        if url.path.hasSuffix("/timeline") {
            state.timelines += 1
            let rows = ["b","human","missing","question","off"].map { id in
                ["id":id, "direction":id == "human" ? "human" : "employee", "channel":"Desk",
                 "kind":id == "question" ? "question" : "message", "time":"now", "text":"hello",
                 "receipt":"pending"] as [String:Any]
            }
            var flagged = rows
            for i in [0,1,3,4] { flagged[i]["display_ack"] = i != 4 }
            return (try JSONSerialization.data(withJSONObject:["path":url.path,"rows":flagged]), response)
        }
        return (try ChatSample.load().read(url.path), response)
    }
    await desk.openChat("test", port: "9898")
    let target = try #require(desk.destination)
    await desk.chatRead(.poll)
    for id in ["human","missing","question","off","unknown"] {
        await desk.display(id, at: target, active: true, visible: true)
    }
    await desk.display("b", at: target, active: false, visible: true)
    await desk.display("b", at: target, active: true, visible: false)
    #expect(state.requests.isEmpty)
    let previous = state.timelines
    await desk.display("b", at: target, active: true, visible: true)
    try #require(state.requests.count == 2)
    #expect(state.requests.map(\.httpMethod) == ["GET","POST"])
    #expect(state.requests.allSatisfy { $0.value(forHTTPHeaderField:"Cookie") != nil })
    let post = state.requests[1]
    #expect(post.value(forHTTPHeaderField:"Origin") == "http://127.0.0.1:9898")
    let body = try JSONDecoder().decode([String:String].self, from: #require(post.httpBody))
    #expect(body == ["nonce":"n","token":"t","id":"b"])
    #expect(desk.paired == (status != 401))
    #expect(state.timelines == previous + (status == 404 ? 1 : 0))
    await desk.display("b", at: target, active: true, visible: true)
    #expect(state.requests.count == ([200,401].contains(status) ? 2 : 4))
}
