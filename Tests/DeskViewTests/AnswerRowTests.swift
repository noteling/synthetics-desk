import SwiftUI
import Testing
@testable import DeskCore
@testable import SyntheticsDesk

/// The chat itself draws a card answer, not only the list behind it.
@MainActor @Test func theChatDrawsACardAnswer() async throws {
    let question = "question-" + String(repeating: "1", count: 32)
    var open = true
    let desk = DeskSession { request in
        let url = request.url!
        let body: String
        switch url.lastPathComponent {
        case "pair": body = ""
        case "employees": body = #"{"path":"\#(url.path)","rows":[{"id":"cedar","name":"Cedar","route":"configured"}]}"#
        case "timeline":
            body = #"{"path":"\#(url.path)","rows":[{"id":"a","time":"2020-01-01T00:00:00Z","text":"Hi","channel":"Desk","direction":"employee","kind":"message","receipt":"unavailable"}]}"#
        case "inbox":
            let row = #"{"id":"r","employee":"Cedar","employee_id":"cedar","home":"cedar","title":"Which day?","answer":true,"approval":false,"do":false,"ref":{"kind":"question","id":"\#(question)"}}"#
            body = #"{"needs_you":[\#(open ? row : "")],"worth_noticing":[],"blockers":[],"you_could":[],"questions_incomplete":false}"#
        case "answer" where request.httpMethod == "POST":
            open = false
            body = #"{"question":"\#(question)","receipt":"answered"}"#
        case "answer": body = #"{"nonce":"n","token":"t"}"#
        default: throw URLError(.badURL)
        }
        return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: url.path == "/pair" ? 303 : 200,
            httpVersion: nil, headerFields: ["Set-Cookie": "desk=" + String(repeating: "a", count: 64)])!)
    }
    await desk.openChat("fixture", port: "9898")
    await desk.pollPins()
    let pin = try #require(desk.pins(for: "cedar").first)

    /// How tall the messages are, in a window that is never shown.
    func height() async throws -> CGFloat {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil }
        window.contentView = NSHostingView(rootView: ChatBrowser(
            chat: try #require(desk.chat), desk: desk, navigate: { _ in }, admin: {}))
        func tallest(_ view: NSView) -> CGFloat {
            let own = (view as? NSScrollView).flatMap { $0.frame.width > 400 ? $0.documentView?.frame.height : nil }
            return view.subviews.map(tallest).reduce(own ?? 0, max)
        }
        for _ in 0..<20 {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        return window.contentView.map(tallest) ?? 0
    }
    let before = try await height()
    try #require(before > 0 && before < 700)
    desk.editReply((1...60).map { "Line \($0)" }.joined(separator: "\n\n"), for: pin)
    await desk.sendReply(pin, done: false)
    try #require(desk.pins(for: "cedar").isEmpty)
    let after = try await height()
    #expect(after > 1000, "before \(before), after \(after)")

    // The line that says what was answered.
    let chat = try #require(desk.chat)
    var row = try #require(desk.transcript(of: chat).last)
    func bubble(_ row: ChatMessage) -> CGFloat {
        NSHostingView(rootView: ChatBubble(desk: desk, message: row, previous: nil, next: nil, name: "Cedar",
                                           newReply: false, admin: {}).frame(width: 480).fixedSize()).fittingSize.height
    }
    let named = bubble(row)
    row.answered = nil
    #expect(named > bubble(row) + 10)
}
