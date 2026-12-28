import SwiftUI
import Testing
@testable import DeskCore
@testable import SyntheticsDesk

@MainActor private final class Saved: SessionStore {
    var session: SavedSession?
    init(_ session: SavedSession?) { self.session = session }
    func load() throws -> SavedSession? { session }
    func save(_ session: SavedSession) throws { self.session = session }
    func update(_ session: SavedSession) throws { self.session = session }
    func remove() throws { session = nil }
}

/// The names are drawn, and nothing about them can be opened, searched or saved.
@MainActor @Test func savedNamesAreOnlyShown() async throws {
    var session = try #require(SavedSession(cookie: "desk=" + String(repeating: "a", count: 64), port: 9898))
    session.people = ["Ash", "Birch", "Cedar"].compactMap { SavedPerson(id: $0.lowercased(), name: $0) }
    var status = 0
    let desk = DeskSession(store: Saved(session)) { request in
        guard status > 0 else { throw URLError(.cannotConnectToHost) }
        return (Data(), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
    await desk.resume()
    try #require(desk.unreachable && desk.savedPeople.count == 3)

    let suite = "opening-chat-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let order = try JSONEncoder().encode(["cedar"])
    defaults.set(order, forKey: "directMessageOrder.v1")

    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 500),
                          styleMask: [.titled], backing: .buffered, defer: false) // never shown
    window.isReleasedWhenClosed = false
    defer { window.contentView = nil }
    window.contentView = NSHostingView(rootView: OpeningChat(desk: desk).defaultAppStorage(defaults))
    func views<V: NSView>(_ type: V.Type, in view: NSView? = nil) -> [V] {
        guard let view = view ?? window.contentView else { return [] }
        return ((view as? V).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }
    func settle() async throws {
        for _ in 0..<20 {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
    }
    try await settle()
    let list = try #require(views(NSTableView.self).first)
    #expect(list.numberOfRows == 4) // Three names and "Checking status…".
    #expect(!views(NSTextField.self).contains { $0.isEditable }) // No "Find someone": Return would open a person.
    list.selectRowIndexes([0], byExtendingSelection: false)
    try await settle()
    #expect(desk.chat == nil && desk.unreachable)
    #expect(defaults.data(forKey: "directMessageOrder.v1") == order)

    status = 403
    await desk.pollChat()
    try await settle()
    #expect(views(NSTableView.self).isEmpty) // Refused: the names are gone at once.
}
