import Foundation
import Testing
@testable import DeskCore

@Test func developmentIsOffUnlessAskedFor() {
    #expect(!Development.isOn(["Desk"]))
    #expect(!Development.isOn(["--development"])) // the program's own name
    #expect(!Development.isOn(["Desk", "--check-bundle"]))
    #expect(Development.isOn(["Desk", "--development"]))
}

@MainActor @Test func developmentConnectsWithANameAndNoCode() async throws {
    var requests = [URLRequest]()
    let desk = DeskSession { request in
        requests.append(request)
        let connecting = request.url!.path == "/development/connect"
        let headers = ["Set-Cookie": "desk=" + String(repeating: "ab", count: 32) + "; HttpOnly"]
        return (Data(#"{"path":"/api/v1/chat/employees","rows":[]}"#.utf8),
                HTTPURLResponse(url: request.url!, statusCode: connecting ? 303 : 200, httpVersion: nil, headerFields: headers)!)
    }
    await desk.openDevelopment(as: .juniper)
    let first = try #require(requests.first)
    #expect(first.url?.absoluteString == "http://127.0.0.1:8767/development/connect")
    #expect(first.httpBody == Data("who=juniper".utf8))
    #expect(first.value(forHTTPHeaderField: "Origin") == "http://127.0.0.1:8767")
    #expect(desk.paired)
    #expect(desk.chat != nil)
}

@MainActor @Test func aNormalServiceRefusesDevelopment() async {
    let desk = DeskSession { request in
        (Data(), HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!)
    }
    await desk.openDevelopment(as: .david)
    #expect(!desk.paired)
    #expect(desk.message == "That isn’t a Desk development service.")
}
