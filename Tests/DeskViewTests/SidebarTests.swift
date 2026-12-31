import SwiftUI
import Testing
@testable import DeskCore
@testable import SyntheticsDesk

/// After "Find someone" everyone comes back. The list must not stay pushed down, and whoever was chosen must be in view.
/// One size at a time: with two of these windows at once, Return in one is sometimes lost.
@MainActor @Test(.serialized, arguments: [6, 40]) func findingSomeoneLeavesTheListInPlace(count: Int) async throws {
    @MainActor final class Choice: ObservableObject { @Published var id: String? = "employee-100" }
    struct Side: View {
        @ObservedObject var choice: Choice
        let people: [ChatEmployee]
        var body: some View {
            EmployeeSidebar(people: people, sample: true, selected: choice.id, more: false,
                            light: { _ in EmployeeLight(.free, "Idle") }, statusAge: nil, unread: [], pins: { _ in 0 }) {
                // As in the app, the choice shows a moment after the click.
                if case .employee(let id) = $0 { Task { try await Task.sleep(for: .milliseconds(20)); choice.id = id } }
            }
        }
    }
    func all<V: NSView>(_ type: V.Type, in root: NSView) -> [V] {
        ((root as? V).map { [$0] } ?? []) + root.subviews.flatMap { all(type, in: $0) }
    }
    _ = NSApplication.shared
    let choice = Choice()
    let people = try JSONDecoder().decode([ChatEmployee].self, from: JSONSerialization.data(withJSONObject:
        (100..<100 + count).map { ["id": "employee-\($0)", "name": "Person \($0)", "route": "configured"] }))
    let host = NSHostingView(rootView: Side(choice: choice, people: people))
    // Never shown on the screen.
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 220, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.contentView = nil }
    func settle(until done: () -> Bool = { false }) async throws {
        for _ in 0..<12 where !done() { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(10)) }
    }
    try await settle()
    let table = try #require(all(NSTableView.self, in: host).first), clip = try #require(table.enclosingScrollView?.contentView)
    try #require(table.numberOfRows == count && clip.bounds.minY == 0)

    // The last one first: with 40 people they are far below the window. nil leaves the search with Escape.
    for index in [count - 1, count / 2, nil, 2, 0] {
        let field = try #require(all(NSTextField.self, in: host).first { $0.isEditable })
        try #require(window.makeFirstResponder(field))
        let text = try #require(window.firstResponder as? NSTextView)
        text.insertText("\(100 + (index ?? 1))", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await settle { table.numberOfRows == 1 }
        try #require(table.numberOfRows == 1)
        text.doCommand(by: index == nil ? #selector(NSResponder.cancelOperation) : #selector(NSResponder.insertNewline))
        try await settle()
        let step = index.map { "chose \($0)" } ?? "Escape"
        #expect(table.numberOfRows == count)
        if let index { #expect(choice.id == people[index].id) }
        let selected = try #require(people.firstIndex { $0.id == choice.id })
        #expect(clip.bounds.contains(table.rect(ofRow: selected)), "\(step): \(clip.bounds)")
        if count == 6 { #expect(clip.bounds.minY == 0, "\(step): everyone fits") }
    }
}
