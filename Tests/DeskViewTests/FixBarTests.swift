import SwiftUI
import Testing
@testable import DeskCore
@testable import SyntheticsDesk

/// The band above a chat, by default in the narrowest window.
@MainActor private func bar(_ name: String, health: String, fixes: [String], width: CGFloat = 440) async throws -> NSHostingView<some View> {
    let words = ["restart": ("Restart", "\(name) isn’t running"),
                 "start_adapter": ("Start connection", "\(name)’s message connection isn’t running")]
    let list = fixes.map { #"{"action":"\#($0)","label":"\#(words[$0]!.0)","text":"\#(words[$0]!.1)"}"# }.joined(separator: ",")
    let desk = DeskSession { request in
        let path = request.url!.path, body = switch path {
        case "/api/v1/inbox": """
            {"needs_you":[],"worth_noticing":[],"blockers":[],"you_could":[],"questions_incomplete":false,
             "team":[{"employee_id":"cedar","employee":"\(name)","state":"blocked","health":"\(health)",
                      "questions_state":"ok","needs_count":0,"fixes":[\(list)]}]}
            """
        case _ where path.hasSuffix("/employees"):
            #"{"path":"\#(path)","rows":[{"id":"cedar","name":"\#(name)","route":"configured"}]}"#
        default: #"{"path":"\#(path)","rows":[]}"#
        }
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: path == "/pair" ? 303 : 200,
            httpVersion: nil, headerFields: ["Set-Cookie": "desk=" + String(repeating: "a", count: 64)])!)
    }
    await desk.openChat("code", port: "9898")
    await desk.pollPins()
    let person = try #require(desk.chat?.employees.rows.first)
    let host = NSHostingView(rootView: FixBar(desk: desk, person: person).frame(width: width)
        .environment(\.colorScheme, .light))
    host.frame.size = host.fittingSize
    host.layoutSubtreeIfNeeded()
    if let folder = ProcessInfo.processInfo.environment["FIXBAR_PICTURES"],
       let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
        host.cacheDisplay(in: host.bounds, to: image)
        let file = "\(name.count)-\(health)-\(fixes.joined(separator: "+")).png"
        try image.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: file))
    }
    return host
}

/// Side by side, two of them squeeze each other's words into narrow columns. Wide enough here that no words
/// wrap: only a second line makes the band taller.
@MainActor @Test func everyFixGetsItsOwnLine() async throws {
    let one = try await bar("Ada", health: "down", fixes: ["restart"], width: 900).fittingSize.height
    let two = try await bar("Ada", health: "down", fixes: ["restart", "start_adapter"], width: 900).fittingSize.height
    #expect(two > one + 16 && two < one * 2 + 8)
}
