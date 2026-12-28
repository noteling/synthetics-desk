import SwiftUI
import Testing
@testable import DeskCore
@testable import SyntheticsDesk

@MainActor @Test func sendKeepsViewport() async throws {
    let sample = try ChatSample.load()
    @MainActor final class Probe { var measure: (() -> Void)? }
    let probe = Probe()
    let desk = DeskSession { request in
        let url = request.url!
        let data: Data
        switch url.lastPathComponent {
        case "pair": data = Data()
        case "send":
            if request.httpMethod == "POST" {
                probe.measure?()
                data = Data(#"{"thread":"t","id":"ack","receipt":"accepted"}"#.utf8)
            } else { data = Data(#"{"nonce":"n","token":"t"}"#.utf8) }
        default: data = try sample.read(url.path)
        }
        return (data, HTTPURLResponse(url: url, statusCode: url.path == "/pair" ? 303 : 200,
            httpVersion: nil, headerFields: ["Set-Cookie": "desk=" + String(repeating: "a", count: 64)])!)
    }
    await desk.openChat("fixture", port: "9898")
    let target = try #require(desk.destination)
    let model = try #require(desk.chat)
    let host = NSHostingView(rootView: ChatBrowser(chat: model, desk: desk, navigate: { _ in }, admin: {})
        .frame(width: 900, height: 500))
    host.frame.size = host.fittingSize
    func height(_ view: NSView) -> CGFloat {
        if view is NSScrollView && view.frame.width > 400 { return view.frame.height }
        return view.subviews.map { height($0) }.max() ?? 0
    }
    host.layoutSubtreeIfNeeded()
    let initial = height(host)
    try #require(initial > 200)
    var measured = false
    probe.measure = {
        host.layoutSubtreeIfNeeded()
        #expect(height(host) == initial)
        measured = true
    }
    desk.edit("Hello", at: target)
    await desk.compose(target)
    probe.measure = nil
    #expect(measured)
}
