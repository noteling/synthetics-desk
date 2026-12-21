import CryptoKit
import ImageIO
import SwiftUI
import Testing
@testable import DeskCore
@testable import SyntheticsDesk

// Offscreen only. The bottom-anchored transcript can be just 214 points tall
// at the minimum window size. A loaded JPEG must not take that entire space.
// At standard height the preview should not shift the anchor on load either.
@MainActor @Test(arguments: [214.0, 494.0])
func jpegLeavesRoomForHistory(height: CGFloat) async throws {
    let context = try #require(CGContext(data: nil, width: 600, height: 900, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let buffer = NSMutableData()
    let dst = try #require(CGImageDestinationCreateWithData(buffer, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(dst, try #require(context.makeImage()), nil)
    try #require(CGImageDestinationFinalize(dst))
    let bytes = buffer as Data
    let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    let sample = try ChatSample.load()
    var downloaded = false
    let desk = DeskSession { request in
        let url = request.url!
        var headers = ["Set-Cookie": "desk=" + String(repeating: "a", count: 64)]
        let data: Data
        switch url.lastPathComponent {
        case "pair": data = Data()
        case "timeline":
            data = Data("""
            {"path":"\(url.path)","rows":[
              {"id":"pic","time":"now","text":"","channel":"Desk","direction":"human",
               "kind":"attachment","receipt":"accepted","attachments":[
                {"handle":"\(digest)","sha256":"\(digest)","name":"pic.jpg","mime":"image/jpeg","size":\(bytes.count)}]},
              {"id":"prior","time":"then","text":"Hello","channel":"Desk","direction":"employee",
               "kind":"message","receipt":"delivered"}]}
            """.utf8)
        case digest:
            downloaded = true
            headers["Content-Type"] = "image/jpeg"
            data = bytes
        default: data = try sample.read(url.path)
        }
        return (data, HTTPURLResponse(url: url, statusCode: url.path == "/pair" ? 303 : 200,
                                      httpVersion: nil, headerFields: headers)!)
    }
    await desk.openChat("fixture", port: "9898")
    let rows = try #require(desk.chat?.timeline)
    try #require(rows.map(\.id) == ["prior", "pic"])
    let bubble = ChatBubble(desk: desk, message: rows[1], previous: rows[0].direction, next: nil,
                            name: "Fern", newReply: false, admin: {}, viewportHeight: height)
    let host = NSHostingView(rootView: bubble.frame(width: 480).fixedSize())
    let initial = host.fittingSize.height
    host.frame.size = host.fittingSize
    for _ in 0..<40 {
        host.layoutSubtreeIfNeeded()
        if downloaded && host.fittingSize.height != initial { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(downloaded)
    let loaded = host.fittingSize.height
    #expect(initial >= (height == 214 ? 130 : 300)) // Reserve the thumbnail even before the download completes.
    #expect(loaded <= height - 56)
    #expect(loaded == initial)
}
