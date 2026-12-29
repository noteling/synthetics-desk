import Foundation
import Testing
@testable import DeskCore

private func caret(_ offset: Int) -> NSRange { NSRange(location: offset, length: 0) }

@Test func numberedAndEmpty() {
    #expect(Markdown.enter("9. 🐦", selection: caret(5)) == .replace(caret(5), "\n10. ", caret(10)))
    #expect(Markdown.enter("Hello\n10. ", selection: caret(10)) ==
        .replace(NSRange(location: 6, length: 4), "", caret(6)))
}

@Test func bulletsAndMiddle() {
    #expect(Markdown.enter("- abc", selection: caret(3)) == .replace(caret(3), "\n- ", caret(6)))
    #expect(Markdown.enter("- ", selection: caret(2)) == .replace(NSRange(location: 0, length: 2), "", caret(0)))
}

@Test func returnPriority() {
    #expect(Markdown.enter("Send", selection: caret(4)) == .send)
    #expect(Markdown.enter("1. ", selection: caret(3), shift: true) == .replace(caret(3), "\n", caret(4)))
    #expect(Markdown.enter("Send", selection: caret(4), marked: true) == .inputMethod)
    #expect(Markdown.enter("```\n- a", selection: caret(7)) == .replace(caret(7), "\n", caret(8)))
}

@Test func commandReturnAlwaysSends() {
    for text in ["Send", "1. one\n2. two", "- item", "1. ", "```\ncode"] {
        let end = caret(text.utf16.count)
        #expect(Markdown.enter(text, selection: end, command: true) == .send)
    }
    // Return alone still continues the list; an input method keeps its own Return.
    #expect(Markdown.enter("1. one", selection: caret(6)) == .replace(caret(6), "\n2. ", caret(10)))
    #expect(Markdown.enter("1. one", selection: caret(6), command: true, marked: true) == .inputMethod)
}

@Test func inlineEdits() {
    let range = NSRange(location: 2, length: 3)
    #expect(Markdown.wrap("🐦abc", selection: range, marker: "**") ==
        .replace(range, "**abc**", NSRange(location: 4, length: 3)))
    #expect(Markdown.wrap("", selection: caret(0), marker: "*") == .replace(caret(0), "**", caret(1)))
}

@Test func safeBubble() {
    let body = Markdown.render("1. **Plan**\n- *check* `code`\n[site](https://example.org) <b>raw</b>")
    #expect(String(body.characters) == "1. Plan\n• check code\nsite (https://example.org) <b>raw</b>")
    #expect(body.runs.allSatisfy { $0.link == nil })
    #expect(body.runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized })
    #expect(body.runs.contains { $0.inlinePresentationIntent == .emphasized })
    #expect(body.runs.contains { $0.inlinePresentationIntent == .code })
    let fenced = Markdown.render("```swift\n**literal**\n```")
    #expect(String(fenced.characters) == "**literal**")
    #expect(fenced.inlinePresentationIntent == .code)
}
