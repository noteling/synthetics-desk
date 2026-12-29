import SwiftUI
import Testing
@testable import DeskCore
@testable import SyntheticsDesk

/// A sheet can't be taller than Desk's smallest window, whatever the plan says: its buttons must stay in reach.
@MainActor @Test func theSetupSheetFitsAnyPlan() async throws {
    func plan(people: Int, first: Bool, changes: Bool, approvals: Bool,
              folder: String = String(repeating: "long-folder/", count: 12)) throws -> SetupPlan {
        let value: [String: Any] = [
            "id": String(repeating: "ab", count: 32), "root": "/Users/dana/.synthetics/" + folder,
            "human": "dana", "employees": (0..<people).map {
                ["id": "employee-\($0)", "name": "Employee number \($0)", "home": "/r/e\($0)", "new": $0 == 1] },
            "left_out": [["home": "/r/moss", "why": "its humans.json doesn't name an owner"]],
            "no_longer": first ? [] : ["birch"], "approvals": approvals, "first": first, "changes": changes,
            "signs_out": !first && changes,
            "can": ["read your direct chats with these employees and send messages as you",
                    "show the questions they have open for you, with their full text",
                    "send your answers to those questions",
                    "start an employee that has stopped, and raise an employee's daily limit until midnight UTC, when you choose it and confirm",
                    "approve or decline what an employee asks to do, such as pressing a button on a website. Every approval needs Touch ID or your Mac password"]]
        return try JSONDecoder().decode(SetupPlan.self, from: JSONSerialization.data(withJSONObject: value))
    }
    _ = NSApplication.shared
    let many = (0..<9).map { Installed(python: "/python\($0)", package: "/k", root: "/r", homes: ["fern", "ash"]) }
    let shown: [(String, SetupFlow.Step)] = [
        ("first-usual", .plan(try plan(people: 7, first: true, changes: true, approvals: true, folder: ""), note: nil)),
        ("first-many", .plan(try plan(people: 200, first: true, changes: true, approvals: false, folder: ""), note: nil)),
        ("first", .plan(try plan(people: 2, first: true, changes: true, approvals: true), note: "Something changed, so nothing was done. This is the new plan.")),
        ("changed", .plan(try plan(people: 200, first: false, changes: true, approvals: false),
                          note: "Something changed, so nothing was done. This is the new plan.")),
        ("same", .plan(try plan(people: 3, first: false, changes: false, approvals: true), note: nil)),
        ("which", .which(many)), ("owner", .owner(["dana", "eli"])),
        ("looking", .looking), ("stopped", .stopped(SetupRefusal(code: "not_started").words)),
        ("waiting", .waiting((0..<30).map { "Employee \($0)" }))]
    for (name, step) in shown {
        let flow = SetupFlow(find: { [] }, command: { SetupCommand(installed: $0, choice: $1, folder: URL(fileURLWithPath: "/")) })
        flow.show(step)
        let host = NSHostingView(rootView: SetupSheet(setup: flow, unsent: 2) {}.background(DeskStyle.page))
        let size = host.fittingSize
        #expect(size.width == 580 && size.height > 80 && size.height <= 470, "\(name): \(size)")
        // Never shown on the screen.
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        for _ in 0..<20 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(10)) }
        if name.hasPrefix("first-") {
            // Whom Desk will reach and what macOS may show must be seen before the click, not found by scrolling.
            let hidden = scrollers(in: host).contains { ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height + 1 }
            #expect(hidden == (name == "first-many"), "\(name)")
        }
        defer { window.contentView = nil }
        guard let out = ProcessInfo.processInfo.environment["OUT"] else { continue }
        let picture = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: picture)
        try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out + "/" + name + ".png"))
    }
}

@MainActor private func scrollers(in view: NSView) -> [NSScrollView] {
    (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap { scrollers(in: $0) }
}
