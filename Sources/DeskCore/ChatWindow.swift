import Foundation

/// Which of the loaded messages are on screen, oldest first. The list builds every row it is given,
/// so it is never given more than `limit`, however long the chat or however many older pages are loaded.
public struct ChatWindow: Equatable {
    public static let limit = 40
    public static let step = 26

    /// The newest message shown while he reads older ones. nil follows the latest.
    private var last: String?
    public init() {}

    public func range(in ids: [String]) -> Range<Int> {
        // A message that is gone (a fresh first page) means back to the latest.
        let end = last.flatMap { ids.firstIndex(of: $0) }.map { $0 + 1 } ?? ids.count
        return max(0, end - Self.limit)..<end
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

    public mutating func latest() { last = nil }

    /// He is reading further up: keep exactly these rows, so a new reply can't move what he reads.
    public mutating func hold(in ids: [String]) {
        if showsLatest(in: ids) { last = ids.last }
    }

    private mutating func show(from start: Int, in ids: [String]) {
        let end = min(max(0, start) + Self.limit, ids.count)
        last = ids[end - 1]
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
