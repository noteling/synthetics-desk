import AppKit
import Testing
@testable import SyntheticsDesk

// Through the real key paths: AppKit offers Command combinations to
// performKeyEquivalent, and everything else to keyDown. Never shown on screen.
@MainActor @Test func commandReturnSendsFromAList() throws {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [],
                          backing: .buffered, defer: true)
    let view = DraftView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
    window.contentView = view
    try #require(window.makeFirstResponder(view))
    var sent = 0
    view.send = { sent += 1 }
    func press(_ flags: NSEvent.ModifierFlags, key: UInt16 = 36) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: key))
    }
    let list = "1. one\n2. two"
    for key: UInt16 in [36, 76] {
        view.string = list
        view.setSelectedRange(NSRange(location: list.utf16.count, length: 0))
        #expect(view.performKeyEquivalent(with: try press(.command, key: key)))
        #expect(view.string == list)
    }
    #expect(sent == 2)
    view.keyDown(with: try press([]))
    #expect(sent == 2 && view.string == list + "\n3. ")
    view.string = "Hello"
    view.setSelectedRange(NSRange(location: 5, length: 0))
    view.keyDown(with: try press([]))
    #expect(sent == 3 && view.string == "Hello")
}
