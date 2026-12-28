import Foundation

/// Which of the loaded messages are on screen, oldest first. The list builds every row it is given,
/// so it is never given more than `limit`, however long the chat or however many older pages are loaded.
/// Only what arrives while he reads further up comes on top of that, and at most `limit` again.
public struct ChatWindow: Equatable {
    public static let limit = 40
    public static let step = 26

    /// The newest message shown while he reads older ones. nil follows the latest.
    private var last: String?
    /// Whether what arrives after `last` is shown below it.
    private var grows = false
    public init() {}

    public func range(in ids: [String]) -> Range<Int> {
        // A message that is gone (a fresh first page) means back to the latest.
        guard let end = held(in: ids) else { return max(0, ids.count - Self.limit)..<ids.count }
        return max(0, end - Self.limit)..<(grows ? min(end + Self.limit, ids.count) : end)
    }

    public func showsLatest(in ids: [String]) -> Bool { range(in: ids).upperBound == ids.count }

    /// Show older messages that are already loaded. False when there are none, so they must be fetched.
    public mutating func older(in ids: [String]) -> Bool {
        let start = range(in: ids).lowerBound
        guard start > 0 else { return false }
        show(from: start - Self.step, in: ids)
        return true
    }

    /// A page was added above `first`, which was the oldest one loaded.
    public mutating func added(above first: String, in ids: [String]) {
        guard let index = ids.firstIndex(of: first), index > 0 else { return }
        show(from: index - Self.step, in: ids)
    }

    public mutating func latest() { (last, grows) = (nil, false) }

    /// He is reading further up: keep these rows and put a new reply below them, so it can't move what he
    /// reads and is there when he scrolls down.
    public mutating func hold(in ids: [String]) {
        guard showsLatest(in: ids), !(grows && held(in: ids) != nil) else { return }
        (last, grows) = (ids.last, true)
    }

    private func held(in ids: [String]) -> Int? { last.flatMap { ids.firstIndex(of: $0) }.map { $0 + 1 } }

    private mutating func show(from start: Int, in ids: [String]) {
        let end = min(max(0, start) + Self.limit, ids.count)
        (last, grows) = (ids[end - 1], end == ids.count)
    }
}

/// Where the shown messages sit in the view: `top` is 0 at the first line and falls below 0 as he scrolls down.
public struct ChatPlace: Equatable {
    private let top, height, room: CGFloat
    public init(top: CGFloat, height: CGFloat, room: CGFloat) {
        (self.top, self.height, self.room) = (top, height, room)
    }

    public var atEnd: Bool { top + height <= room + 40 }

    /// He moved up, away from the end. A tall reply or a new window size also leaves the end for a moment,
    /// but changes the height or the room, and that is not him: the chat must keep following.
    public func leftEnd(from old: ChatPlace) -> Bool {
        !atEnd && top > old.top && !resized(from: old)
    }

    public func resized(from old: ChatPlace) -> Bool { height != old.height || room != old.room }
}
