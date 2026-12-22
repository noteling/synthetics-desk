import SwiftUI
import Testing
@testable import DeskCore
@testable import SyntheticsDesk

@MainActor @Test(arguments: [true, false])
func readableQuestion(readOnly: Bool) throws {
    let text = String(repeating: "Context and a long line that wraps in the narrow sidebar.\n", count: 15) + "Proceed?"
    let encoded = String(decoding: try JSONEncoder().encode(text), as: UTF8.self)
    func row(_ body: String) throws -> Item {
        let data = Data("""
        {\(readOnly ? "\"questions_incomplete\":false," : "")
         "needs_you":[{"id":"r","employee":"Ash","employee_id":"ash","home":"south",
         "title":"Context…","body":\(body),"ref":{"kind":"question","id":"q"}}],
         "worth_noticing":[],"blockers":[],"you_could":[]}
        """.utf8)
        let inbox = try JSONDecoder().decode(Inbox.self, from: data)
        var board = PinBoard()
        board.update(inbox)
        let item = try #require(board.rows.first?.item)
        #expect(item.canAnswer == !readOnly)
        return item
    }
    let full = try row(encoded)
    let summary = try row("null")
    #expect(full != summary)
    func height(_ item: Item) -> CGFloat {
        NSHostingView(rootView: VStack {
            LiveRow(item: item, desk: DeskSession())
        }.frame(width: 220).fixedSize()).fittingSize.height
    }
    #expect(height(full) > height(summary) + 300)
}
