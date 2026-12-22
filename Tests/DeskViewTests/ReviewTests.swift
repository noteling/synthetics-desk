import SwiftUI
import Testing
@testable import DeskCore
@testable import SyntheticsDesk

@MainActor @Test(arguments: [true, false])
func reviewKeepsAnswerControlsVisible(pin: Bool) async throws {
    let sample = try ChatSample.load()
    let body = String(repeating: "Decision and context\n", count: 55) + "Proceed?"
    let question = try JSONEncoder().encode(["question_id": "question-19", "body": body,
                                             "nonce": "fixture", "token": "fixture"])
    // Last pin is well below the shelf viewport. Simulate the click after
    // scrolling by resolving that pin, not the first visible question.
    let rows = (0..<20).map { index in
        """
        {"id":"r\(index)","employee":"Ash","employee_id":"ash","home":"south",
        "title":"Decision","ref":{"kind":"question","id":"question-\(index)"}}
        """
    }.joined(separator: ",")
    @MainActor final class Feed { var removed = false }
    let feed = Feed()
    let desk = DeskSession { request in
        let url = request.url!
        let data: Data
        switch url.path {
        case "/pair": data = Data()
        case "/api/v1/inbox":
            data = Data("""
            {"needs_you":[\(feed.removed ? "" : rows)],
            "worth_noticing":[],"blockers":[],"you_could":[]}
            """.utf8)
        case "/api/v1/q/south/question-19": data = question
        default: data = try sample.read(url.path)
        }
        return (data, HTTPURLResponse(url: url, statusCode: url.path == "/pair" ? 303 : 200,
            httpVersion: nil, headerFields: ["Set-Cookie": "desk=" + String(repeating: "a", count: 64)])!)
    }
    await desk.pair("fixture")
    let row = try #require(desk.inbox?.needs_you.last)
    if pin {
        await desk.chatRead(.start)
        await desk.chatRead(.employee("ash"))
        try #require(desk.chat?.timeline.isEmpty == true)
        let last = try #require(desk.pins(for: "ash").last?.item)
        try #require(last == row)
        let target = try #require(desk.destination)
        desk.edit("Unsent chat", at: target)
        await desk.openPin(last)
        desk.edit("Private answer", at: target)
    } else {
        await desk.open(row)
    }
    let editor = try #require(desk.editor)
    #expect(editor.question.body == body)
    let host = NSHostingView(rootView: VStack {
        LiveAnswer(desk: desk, editor: editor, suggestion: false)
    }.frame(width: 480).fixedSize())
    let height = host.fittingSize.height
    #expect(height <= 380)
    #expect(height >= 200)
    desk.close()
    if pin {
        let target = try #require(desk.destination)
        #expect(desk.draft(at: target) == "Unsent chat")
        feed.removed = true
        await desk.pollPins()
        try #require(desk.message == nil)
        await desk.openPin(row)
        #expect(desk.editor == nil)
        #expect(desk.message?.contains("Refresh") == true)
    }
}
