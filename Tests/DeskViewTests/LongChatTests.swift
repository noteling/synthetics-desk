@preconcurrency import Darwin
import SwiftUI
import Testing
@testable import DeskCore
@testable import SyntheticsDesk

// Desk 0.2.0 was caught laying out one chat forever: a full core, 18 GB, and no return to the run loop.
// The real chat view with long, uneven messages, driven the ways a person and a poll drive it.
// Uses only calls that c9b36f6 (0.2.1) has too, so the same file can be run there to see it fail.
// A stuck main thread can't fail a test, so a separate thread ends the process and names the step.
// More rounds: DESK_LONG_CHAT_ROUNDS=200 swift test --filter longChatSettles

private final class Watchdog: @unchecked Sendable {
    private let lock = NSLock()
    private var beat = ProcessInfo.processInfo.systemUptime
    private var step = "start"
    private var done = false

    static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }

    init(stall: Double = 10, growth: UInt64 = 1 << 30) {
        let start = Self.footprint()
        Thread.detachNewThread { [self] in
            while true {
                Thread.sleep(forTimeInterval: 0.1)
                lock.lock()
                let (finished, waited, now) = (done, ProcessInfo.processInfo.systemUptime - beat, step)
                lock.unlock()
                if finished { return }
                let used = Self.footprint()
                if waited > stall || used > start + growth {
                    let text = "LONG CHAT STUCK step=\(now) seconds=\(Int(waited)) grew=\((Int64(used) - Int64(start)) >> 20) MB\n"
                    FileHandle.standardError.write(Data(text.utf8))
                    _exit(70)
                }
            }
        }
    }

    func at(_ name: String) {
        lock.lock(); defer { lock.unlock() }
        beat = ProcessInfo.processInfo.systemUptime
        step = name
    }

    func finish() { lock.lock(); done = true; lock.unlock() }
}

private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

/// Two people, newest message first, a hundred to a page, like the service.
@MainActor private final class LongChats {
    private var rows = [String: [[String: Any]]]()
    private var count = 0
    var random: Seeded

    init(seed: UInt64) {
        random = Seeded(state: seed)
        for person in ["fern", "ash"] { for _ in 0..<250 { add(to: person) } }
    }

    func add(to person: String, _ own: String? = nil, id: String? = nil) {
        count += 1
        let human = id != nil || count % 3 == 0
        let line = "A sentence of ordinary length that has to wrap when the window is narrow. "
        let text: String
        switch Int.random(in: 0..<8, using: &random) {
        case 0: text = "Yes."
        case 1, 2: text = String(repeating: line, count: 2)
        case 3, 4: text = (0..<Int.random(in: 3..<25, using: &random)).map { "- **Point \($0)** " + line }.joined(separator: "\n")
        case 5: text = "```\n" + String(repeating: "let value = 1\n", count: 30) + "```"
        case 6: text = String(repeating: line, count: 80)
        default: text = String(repeating: line + "\n\n", count: Int.random(in: 1..<40, using: &random))
        }
        rows[person, default: []].append([
            "id": id ?? "m\(count)", "direction": human ? "human" : "employee", "channel": "Desk",
            "time": "2026-12-28T0\(count / 60 % 10):\(String(format: "%02d", count % 60)):00Z",
            "kind": "message", "text": own ?? text, "receipt": human ? "accepted" : "unavailable"])
    }

    func newest(_ person: String) -> String? { rows[person]?.last?["id"] as? String }

    func answer(_ url: URL) throws -> Data {
        let parts = url.path.split(separator: "/").map(String.init)
        if url.lastPathComponent == "employees" {
            return try JSONSerialization.data(withJSONObject: ["path": url.path, "rows": [
                ["id": "fern", "name": "Fern", "route": "configured"], ["id": "ash", "name": "Ash", "route": "configured"]]])
        }
        guard parts.count == 5, parts[4] == "timeline", let all = rows[parts[3]] else { throw URLError(.badURL) }
        // A cursor names how many messages are older than the page before it.
        let cursor = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "older" }?.value
        let end = cursor.flatMap { Int($0.dropFirst()) } ?? all.count
        let start = max(0, end - 100)
        var page: [String: Any] = ["path": url.path, "rows": Array(all[start..<end].reversed())]
        if let cursor { page["cursor"] = cursor }
        if start > 0 { page["older"] = "h\(start)" }
        return try JSONSerialization.data(withJSONObject: page)
    }
}

private struct LiveChat: View {
    let desk: DeskSession
    var body: some View {
        if let chat = desk.chat {
            ChatBrowser(chat: chat, desk: desk, navigate: { read in Task { await desk.chatRead(read) } }, admin: {})
        }
    }
}

@MainActor private func spin(_ seconds: Double) {
    let end = Date(timeIntervalSinceNow: seconds)
    while Date() < end { _ = RunLoop.main.run(mode: .default, before: min(end, Date(timeIntervalSinceNow: 0.02))) }
}

@MainActor private func transcript(in view: NSView?) -> NSScrollView? {
    guard let view else { return nil }
    // The transcript is the tallest thing that scrolls beside the people list.
    let found = view.subviews.compactMap { transcript(in: $0) }
    let own = (view as? NSScrollView).flatMap { $0.documentView is NSTableView || $0.documentView is NSTextView ? nil : $0 }
    return (found + (own.map { [$0] } ?? [])).max { $0.frame.height < $1.frame.height }
}

@MainActor @Test(arguments: [UInt64(1), 2, 3])
func longChatSettles(seed: UInt64) async throws {
    let chats = LongChats(seed: seed)
    let desk = DeskSession { request in
        let url = request.url!
        let pairing = url.path == "/pair"
        return (pairing ? Data() : try chats.answer(url),
                HTTPURLResponse(url: url, statusCode: pairing ? 303 : 200, httpVersion: nil,
                                headerFields: ["Set-Cookie": "desk=" + String(repeating: "a", count: 64)])!)
    }
    await desk.openChat("fixture", port: "9898")
    try #require(desk.chat?.timeline.count == 100)
    _ = NSApplication.shared
    let watch = Watchdog()
    defer { watch.finish() }
    // Never shown: no window appears and no focus moves.
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: LiveChat(desk: desk))
    defer { window.contentView = nil }
    watch.at("open")
    let opening = ProcessInfo.processInfo.systemUptime
    window.contentView?.layoutSubtreeIfNeeded()
    print("long chat seed \(seed): first layout \(ProcessInfo.processInfo.systemUptime - opening) s")
    spin(1)
    #expect((transcript(in: window.contentView)?.documentView?.frame.height ?? 0) > 1000) // it really is a long chat

    let rounds = ProcessInfo.processInfo.environment["DESK_LONG_CHAT_ROUNDS"].flatMap(Int.init) ?? 12
    for round in 0..<rounds {
        let action = Int.random(in: 0..<6, using: &chats.random)
        watch.at("seed \(seed) round \(round) action \(action)")
        switch action {
        case 0, 1: // one reply, or several at once after Desk was in the background
            for _ in 0..<Int.random(in: 1...4, using: &chats.random) {
                chats.add(to: desk.chat?.employee?.id ?? "fern")
            }
            await desk.pollChat()
        case 2:
            window.setContentSize(NSSize(width: Double.random(in: 720..<1500, using: &chats.random),
                                         height: Double.random(in: 420..<1000, using: &chats.random)))
        case 3:
            if let scroll = transcript(in: window.contentView), let document = scroll.documentView {
                let room = max(1, document.frame.height - scroll.contentView.bounds.height)
                scroll.contentView.scroll(to: NSPoint(x: 0, y: Double.random(in: 0..<room, using: &chats.random)))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        case 4: await desk.chatRead(.moreHistory)
        default: await desk.chatRead(.employee(desk.chat?.employee?.id == "fern" ? "ash" : "fern"))
        }
        spin(0.25)
    }
    // Left alone, it must go quiet: an idle chat uses next to no processor time.
    watch.at("idle")
    spin(1)
    let before = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    spin(3)
    let busy = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - before) / 1e9
    print("long chat seed \(seed): idle CPU \(busy) s of 3, footprint \(Watchdog.footprint() >> 20) MB")
    #expect(busy < 1)
}

/// The real chat in a window that is never shown, for what a person sees when something arrives.
@MainActor private final class Stage {
    let chats: LongChats, desk: DeskSession, window: NSWindow

    init(seed: UInt64) async throws {
        let chats = LongChats(seed: seed)
        self.chats = chats
        desk = DeskSession { request in
            let url = request.url!
            let data: Data
            switch url.lastPathComponent {
            case "pair": data = Data()
            case "send":
                try await Task.sleep(for: .milliseconds(100)) // long enough for "Sending…" to show, as it does for him
                data = Data((request.httpMethod == "POST" ? #"{"thread":"t","id":"mine","receipt":"accepted"}"#
                                                         : #"{"nonce":"n","token":"t"}"#).utf8)
            default: data = try chats.answer(url)
            }
            return (data, HTTPURLResponse(url: url, statusCode: url.path == "/pair" ? 303 : 200, httpVersion: nil,
                                          headerFields: ["Set-Cookie": "desk=" + String(repeating: "a", count: 64)])!)
        }
        await desk.openChat("fixture", port: "9898")
        _ = NSApplication.shared
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: LiveChat(desk: desk))
        window.contentView?.layoutSubtreeIfNeeded()
        try await settle()
        let room = try self.room(), fromEnd = try self.fromEnd()
        try #require(room > 1000)
        #expect(fromEnd < 40) // a chat opens at its end
    }

    /// Spinning the run loop alone doesn't run a Task the view started, such as its own scrolling.
    func settle() async throws {
        for _ in 0..<4 {
            try await Task.sleep(for: .milliseconds(20))
            spin(0.1)
        }
    }

    func scroll() throws -> NSScrollView { try #require(transcript(in: window.contentView)) }
    func place() throws -> CGFloat { try scroll().contentView.bounds.minY }
    func room() throws -> CGFloat {
        let scroll = try self.scroll()
        return try #require(scroll.documentView).frame.height - scroll.contentView.bounds.height
    }
    func fromEnd() throws -> CGFloat { try abs(room() - place()) }

    func go(to y: CGFloat) async throws {
        let scroll = try self.scroll()
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await settle()
        let now = try place()
        #expect(abs(now - y) < 2)
    }

    /// `more` replies before this one, all in the same poll. Above 40 they don't all fit below what he reads.
    func arrive(_ text: String? = nil, id: String? = nil, more: Int = 0) async throws {
        for _ in 0..<more { chats.add(to: "fern") }
        chats.add(to: "fern", text, id: id)
        let newest = chats.newest("fern")
        await desk.pollChat()
        try #require(desk.chat?.timeline.last?.id == newest) // it did arrive
        try await settle()
    }

    /// Presses a button that is the last thing in the chat, with the view scrolled to its end. By accessibility where the
    /// button can be found that way, else with the mouse. Events go to the view, not the window: it stays unshown.
    func press(_ title: String, _ watch: Watchdog) async throws {
        let before = try room()
        if let button = Self.element(title, in: window.contentView as Any, depth: 0), button.accessibilityPerformPress() {
            try await settle()
            if try abs(room() - before) > 2 { return }
        }
        let content = try #require(window.contentView), clip = try scroll().contentView
        for up in stride(from: 18.0, through: 36, by: 6) { // below it: 16 points of margin
            watch.at("press \(title), \(up) points up") // each try waits for the other tests too
            let y = clip.isFlipped ? clip.bounds.maxY - up : clip.bounds.minY + up
            let point = clip.convert(NSPoint(x: clip.bounds.midX, y: y), to: nil)
            let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point)
            if let button = hit as? NSButton { // its mouseDown waits for a mouseUp of its own and would never return here
                button.performClick(nil)
                try await settle()
                if try abs(room() - before) > 2 { return }
                continue
            }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                if type == .leftMouseDown { hit?.mouseDown(with: event) } else { hit?.mouseUp(with: event) }
            }
            try await settle()
            if try abs(room() - before) > 2 { return }
        }
        Issue.record("Pressing “\(title)” changed nothing")
    }

    /// No button at the very end of the chat, where "Back to the latest messages" stands.
    func linkIsGone() throws -> Bool {
        let document = try #require(try scroll().documentView)
        func buttons(in view: NSView) -> [NSView] { view.subviews.flatMap { ($0 is NSButton ? [$0] : []) + buttons(in: $0) } }
        return !buttons(in: document).contains {
            let frame = $0.convert($0.bounds, to: document)
            return (document.isFlipped ? document.bounds.maxY - frame.maxY : frame.minY - document.bounds.minY) < 40
        }
    }

    private static func element(_ title: String, in node: Any, depth: Int) -> (any NSAccessibilityProtocol)? {
        guard depth < 60, let node = node as? any NSAccessibilityProtocol else { return nil }
        if node.accessibilityRole() == .button, node.accessibilityLabel() == title || node.accessibilityTitle() == title {
            return node
        }
        for child in node.accessibilityChildren() ?? [] {
            if let found = element(title, in: child, depth: depth + 1) { return found }
        }
        return nil
    }

    func picture() throws -> Data {
        let clip = try self.scroll().contentView
        let image = try #require(clip.bitmapImageRepForCachingDisplay(in: clip.bounds))
        clip.cacheDisplay(in: clip.bounds, to: image)
        return try #require(image.tiffRepresentation)
    }
}

private let tall = String(repeating: "A line of a long answer.\n\n", count: 60) // several windows high

/// Reading further up, he must keep seeing the same lines when replies arrive.
@MainActor @Test func longChatKeepsYourPlace() async throws {
    let stage = try await Stage(seed: 1)
    defer { stage.window.contentView = nil }
    try await stage.go(to: stage.room() / 2)
    let place = try stage.place()
    // Less room for the chat, as when a card or a longer draft appears, isn't a reason to move him.
    for height in [500.0, 700] {
        stage.window.setContentSize(NSSize(width: 1000, height: height))
        try await stage.settle()
        let now = try stage.place()
        #expect(abs(now - place) < 2, "height \(height)")
    }
    let before = try stage.picture()
    #expect(try stage.picture() == before) // two pictures of the same place are equal, so a difference means it moved
    for text in [nil, tall, "Yes."] {
        try await stage.arrive(text)
        let now = try stage.place()
        #expect(abs(now - place) < 2)
        #expect(try stage.picture() == before)
    }
}

/// At the end, new replies must stay in view, however tall, and so must the end when the window changes.
@MainActor @Test func longChatFollowsAtTheEnd() async throws {
    let stage = try await Stage(seed: 2)
    defer { stage.window.contentView = nil }
    for round in 0..<8 {
        if round == 4 { // read further up for a moment, then come back
            try await stage.go(to: 200)
            try await stage.go(to: stage.room())
        }
        try await stage.arrive(round % 2 == 0 ? tall : nil)
        #expect(try stage.fromEnd() < 40, "round \(round)")
    }
    for size in [NSSize(width: 1000, height: 460), NSSize(width: 760, height: 460), NSSize(width: 1400, height: 900),
                 NSSize(width: 720, height: 700)] {
        stage.window.setContentSize(size)
        try await stage.settle()
        #expect(try stage.fromEnd() < 40, "size \(size)")
        try await stage.arrive(tall)
        #expect(try stage.fromEnd() < 40, "reply after size \(size)")
    }
    // A reply that arrives while a new size is still settling.
    for size in [NSSize(width: 1000, height: 460), NSSize(width: 1000, height: 700), NSSize(width: 760, height: 460)] {
        stage.window.setContentSize(size)
        stage.window.contentView?.layoutSubtreeIfNeeded()
        spin(0.01)
        try await stage.arrive("Yes.", more: 44) // taken for his scrolling, the size would leave the last ones behind the link
        #expect(try stage.fromEnd() < 40, "reply during size \(size)")
        #expect(try stage.linkIsGone(), "link during size \(size)")
    }
}

/// What arrived while he read further up is there when he scrolls down, without a click, and the chat follows again.
@MainActor @Test func longChatShowsWhatArrivedWhenYouScrollDown() async throws {
    let stage = try await Stage(seed: 1)
    defer { stage.window.contentView = nil }
    try await stage.go(to: stage.room() / 2)
    let room = try stage.room(), place = try stage.place(), before = try stage.picture()
    try await stage.arrive(tall)
    try await stage.arrive("Yes.")
    #expect(try stage.room() > room + 500) // a tall reply is below, not just a link
    let now = try stage.place()
    #expect(abs(now - place) < 2) // and what he reads hasn't moved
    #expect(try stage.picture() == before)
    let scroll = try stage.scroll(), grown = try stage.room()
    scroll.contentView.scroll(to: NSPoint(x: 0, y: grown))
    scroll.reflectScrolledClipView(scroll.contentView)
    try await stage.settle()
    #expect(try stage.fromEnd() < 40)
    #expect(try stage.room() < grown) // the oldest rows leave again, so the chat doesn't keep growing
    try await stage.arrive(tall)
    #expect(try stage.fromEnd() < 40)
}

/// Left scrolled up while many replies arrive, the chat builds at most 40 more rows, what he reads stays put, it goes
/// quiet, and "Back to the latest messages" brings it back to its latest 40.
@MainActor @Test func longChatStaysSmallAtItsLimit() async throws {
    let stage = try await Stage(seed: 1)
    defer { stage.window.contentView = nil }
    let watch = Watchdog()
    defer { watch.finish() }
    watch.at("limit: scroll up")
    try await stage.go(to: stage.room() / 2)
    let room = try stage.room(), place = try stage.place(), before = try stage.picture()
    watch.at("limit: 45 replies")
    try await stage.arrive("The newest of them.", more: 44) // 45 in one poll
    try #require(stage.desk.chat?.timeline.count == 145)
    watch.at("limit: compare")
    let now = try stage.place()
    #expect(abs(now - place) < 2)
    #expect(try stage.picture() == before)
    let grown = try stage.room()
    #expect(grown > room + 500)
    watch.at("limit: idle")
    spin(1)
    let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    spin(3)
    let busy = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e9
    print("long chat at its limit: idle CPU \(busy) s of 3, footprint \(Watchdog.footprint() >> 20) MB")
    #expect(busy < 1)

    watch.at("limit: scroll down")
    try await stage.go(to: stage.room())
    let end = try stage.room()
    #expect(abs(end - grown) < 2) // five replies are still behind the link
    #expect(try !stage.linkIsGone())
    watch.at("limit: back to the latest")
    try await stage.press("Back to the latest messages", watch)
    let small = try stage.room()
    #expect(try stage.fromEnd() < 40)
    #expect(try stage.linkIsGone())
    watch.at("limit: a chat opened now")
    // The same chat opened afresh shows its latest 40, so equal height means the same rows.
    stage.window.contentView = NSHostingView(rootView: LiveChat(desk: stage.desk))
    stage.window.contentView?.layoutSubtreeIfNeeded()
    try await stage.settle()
    let fresh = try stage.room()
    #expect(abs(small - fresh) < 2, "after the link \(small), opened afresh \(fresh), at the limit \(grown)")
}

/// Writing while he reads further up takes him to his message, and the answer stays in view.
@MainActor @Test func longChatGoesToWhatYouSend() async throws {
    let stage = try await Stage(seed: 3)
    defer { stage.window.contentView = nil }
    try await stage.go(to: stage.room() / 2)
    try await stage.arrive(more: 44) // so the rows on screen are held, and the end is behind the link
    let target = try #require(stage.desk.destination)
    stage.desk.edit("Hello", at: target)
    await stage.desk.compose(target)
    try await stage.settle()
    #expect(stage.desk.localBubbles(for: "fern").count == 1)
    #expect(try stage.fromEnd() < 40)
    try await stage.arrive("Hello", id: "mine")
    #expect(try stage.fromEnd() < 40)
    try await stage.arrive(tall)
    #expect(try stage.fromEnd() < 40)
}

/// Reading further up in one chat must not open it at the wrong place after a visit to another.
@MainActor @Test func longChatOpensAtTheEndAgain() async throws {
    let stage = try await Stage(seed: 1)
    defer { stage.window.contentView = nil }
    try await stage.go(to: stage.room() / 2)
    for person in ["ash", "fern"] {
        await stage.desk.chatRead(.employee(person))
        try #require(stage.desk.chat?.employee?.id == person)
        try await stage.settle()
        #expect(try stage.fromEnd() < 40, "\(person)")
    }
    try await stage.arrive(tall)
    #expect(try stage.fromEnd() < 40)
}

/// The app's window has no title bar of its own, so what stands above the chat is in the title area:
/// "Test only", "Can’t update this chat right now". The chat must not paint over it.
@MainActor @Test(arguments: ["strip", "warning"])
func longChatLeavesTheLineAboveItVisible(line: String) async throws {
    let stage = try await Stage(seed: 1)
    defer { stage.window.contentView = nil }
    stage.window.styleMask.insert(.fullSizeContentView)
    stage.window.titlebarAppearsTransparent = true
    stage.window.titleVisibility = .hidden
    stage.window.contentView = NSHostingView(rootView: VStack(spacing: 0) {
        if line == "strip" { Color(.sRGB, red: 1, green: 0, blue: 0).frame(height: 28) } else { ChatTrouble() }
        LiveChat(desk: stage.desk)
    }.ignoresSafeArea(.container, edges: .top))
    stage.window.contentView?.layoutSubtreeIfNeeded()
    try await stage.settle()
    let view = try #require(stage.window.contentView)
    try #require(view.safeAreaInsets.top > 14) // there is a title area here, as in the app
    let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: image)
    let scale = CGFloat(image.pixelsWide) / view.bounds.width
    func color(_ x: CGFloat, _ y: CGFloat) throws -> NSColor {
        try #require(image.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB))
    }
    if line == "strip" {
        for x in [200.0, 700] { // above the people, above the messages
            let seen = try color(x, 14)
            #expect(seen.redComponent > 0.8 && seen.greenComponent < 0.3, "x \(x): \(seen)")
        }
    } else { // painted over, everything above the people is one color; with the words there it isn't
        var light: [CGFloat] = []
        for x in stride(from: 90.0, to: 210, by: 0.5) {
            for y in stride(from: 6.0, to: 26, by: 0.5) { light.append(try color(x, y).brightnessComponent) }
        }
        let range = try #require(light.max()) - #require(light.min())
        #expect(range > 0.2, "\(range)")
    }
}
