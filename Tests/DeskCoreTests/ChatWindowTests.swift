import Foundation
import Testing
@testable import DeskCore

private func ids(_ range: Range<Int>) -> [String] { range.map { "m\($0)" } }

@Test func aLongChatShowsOnlyItsLatest() {
    let window = ChatWindow()
    #expect(window.range(in: []) == 0..<0)
    #expect(window.range(in: ids(0..<10)) == 0..<10)
    #expect(window.range(in: ids(0..<1000)) == 960..<1000)
    #expect(window.showsLatest(in: ids(0..<1000)))
}

@Test func olderMessagesReplaceNewerOnesInsteadOfPilingUp() {
    var window = ChatWindow()
    let loaded = ids(0..<100)
    let moved = window.older(in: loaded)
    #expect(moved)
    #expect(window.range(in: loaded) == 34..<74) // m60, the oldest before, is still there
    #expect(!window.showsLatest(in: loaded))
    while window.range(in: loaded).lowerBound > 0 { _ = window.older(in: loaded) }
    #expect(window.range(in: loaded) == 0..<40)
    let movedAgain = window.older(in: loaded)
    #expect(!movedAgain) // nothing older is loaded: fetch
    // The next page arrives above m0. Nothing between the pages is skipped.
    let more = ids(-100..<100)
    window.added(above: "m0", in: more)
    #expect(window.range(in: more) == 74..<114)
    #expect(more[window.range(in: more)].contains("m0"))
    // A reply that arrives now doesn't move what he is reading.
    #expect(window.range(in: more + ["new"]) == 74..<114)
    window.latest()
    #expect(window.range(in: more + ["new"]) == 161..<201)
}

@Test func aReplyDoesNotMoveWhatHeIsReading() {
    var window = ChatWindow()
    var loaded = ids(0..<100)
    window.hold(in: loaded)
    #expect(window.range(in: loaded) == 60..<100) // holding changes nothing on screen
    loaded += ["new"]
    #expect(window.range(in: loaded) == 60..<101) // below what he reads, and nothing leaves above it
    #expect(window.showsLatest(in: loaded))
    window.hold(in: loaded) // still reading: a second hold doesn't jump ahead
    #expect(window.range(in: loaded) == 60..<101)
    let many = loaded + ids(200..<300)
    #expect(window.range(in: many) == 60..<140) // a chat left scrolled up stays small
    #expect(!window.showsLatest(in: many))
    window.latest()
    #expect(window.range(in: loaded) == 61..<101)
    window.hold(in: loaded)
    window.hold(in: ids(500..<600)) // the rows he read are gone: hold the ones shown now
    #expect(window.range(in: ids(500..<601)) == 60..<101)
}

@Test func onlyScrollingUpLeavesTheEnd() {
    func place(_ top: CGFloat, _ height: CGFloat = 5000, _ room: CGFloat = 600) -> ChatPlace {
        ChatPlace(top: top, height: height, room: room)
    }
    let end = place(-4400)
    #expect(end.atEnd)
    #expect(place(-4365).atEnd && !place(-4365).leftEnd(from: end)) // a nudge still follows
    #expect(place(-4300).leftEnd(from: end))
    #expect(!place(-4400, 9000).atEnd && !place(-4400, 9000).leftEnd(from: end)) // a tall reply arrived
    #expect(!place(-4400, 5000, 300).leftEnd(from: end)) // a smaller window
    #expect(!place(-4300, 5600, 600).leftEnd(from: end)) // a narrower window: more lines, and a new place
    #expect(!place(-3000).leftEnd(from: place(-2000))) // on his way down
}

@Test func everyLoadedMessageCanBeReached() {
    var window = ChatWindow()
    let loaded = ids(0..<437)
    var seen = Set(loaded[window.range(in: loaded)])
    while window.older(in: loaded) {
        #expect(window.range(in: loaded).count <= ChatWindow.limit)
        seen.formUnion(loaded[window.range(in: loaded)])
    }
    #expect(seen.count == 437)
}

@Test func aMessageThatIsGoneMeansTheLatest() {
    var window = ChatWindow()
    let moved = window.older(in: ids(0..<100))
    #expect(moved)
    #expect(window.showsLatest(in: ids(500..<600)))
}

@Test func aChatLeftOpenDoesNotGrowForever() throws {
    func page(_ range: Range<Int>, older: String?) throws -> ChatPage<ChatMessage> {
        let rows = range.reversed().map {
            #"{"id":"m\#($0)","time":"now","text":"x","channel":"Desk","direction":"employee","kind":"message","receipt":"delivered"}"#
        }.joined(separator: ",")
        let link = older.map { #","older":"\#($0)""# } ?? ""
        return try ChatPage(path: "/t") { _ in Data(#"{"path":"/t","rows":[\#(rows)]\#(link)}"#.utf8) }
    }
    var open = try page(0..<100, older: "h0")
    for end in stride(from: 150, through: 5000, by: 50) {
        open.refresh(try page(end - 100..<end, older: "h\(end)"))
        #expect(open.rows.count <= 500)
        #expect(open.rows.first?.id == "m\(end - 1)")
        #expect(Set(open.rows.map(\.id)).count == open.rows.count)
    }
}
