import Foundation

public enum ChatError: Error {
    case expired, disabled, missing, restart, unavailable, invalid

    /// The desk answered, and not with a list Desk may show. An ended session is handled on its own.
    var refused: Bool {
        switch self {
        case .disabled, .missing, .restart, .invalid: true
        case .expired, .unavailable: false
        }
    }

    init(status: Int) {
        self = switch status {
        case 401: .expired
        case 403: .disabled
        case 404: .missing
        case 409: .restart
        default: .unavailable
        }
    }

    public var description: String {
        switch self {
        case .expired: "Your Desk session ended. Choose Connect to use Desk again."
        case .disabled: "Chat is disabled."
        case .missing: "Conversation unavailable."
        case .restart: "History changed. Reopen this list."
        case .unavailable: "Couldn’t load chat."
        case .invalid: "Invalid chat page."
        }
    }
}

public struct ChatEmployee: Decodable, Identifiable, Equatable {
    public enum Route: String, Decodable { case configured, unavailable }
    public let id, name: String
    public let route: Route
    public let latest_reply_id: String?
    private let unavailable: Bool?
    /// Their chat can't be read right now. Everything else in this row is then empty, not news.
    public var unreachable: Bool { unavailable == true }
    private struct Processing: Decodable, Equatable {
        let state, message_id: String
        let started_at: String?
    }
    private let processing: Processing?

    /// "Typing" only once this person has started on the message. Until then it's just waiting for them.
    public func typing(at now: Date) -> String? {
        if processing?.state == "queued" { return "Waiting for " + name }
        guard processing?.state == "running" else { return nil }
        let label = name + " is typing…"
        guard let minutes = runningMinutes(at: now) else { return label }
        return label + " · working for \(minutes)m"
    }

    func activity(at now: Date) -> String? {
        switch processing?.state {
        case "queued": return "Queued"
        case "running": return runningMinutes(at: now).map { "Working for \($0)m" } ?? "Working"
        default: return nil
        }
    }

    private func runningMinutes(at now: Date) -> Int? {
        guard processing?.state == "running", let raw = processing?.started_at else { return nil }
        let parser = ISO8601DateFormatter()
        if raw.contains(".") { parser.formatOptions.insert(.withFractionalSeconds) }
        guard let start = parser.date(from: raw), now.timeIntervalSince(start) >= 60 else { return nil }
        return Int(now.timeIntervalSince(start) / 60)
    }
}

public struct ChatMessage: Decodable, Identifiable, Equatable {
    public enum Direction: String, Decodable { case human, employee }
    public enum Kind: String, Decodable { case message, question, approval, attachment }
    public enum Receipt: String, Decodable { case accepted, pending, delivered, failed, unavailable }
    public let id, time: String
    public private(set) var text: String
    public let channel: String
    public let direction: Direction
    public private(set) var kind: Kind

    fileprivate mutating func markRemoved() {
        kind = .message
        attachments = nil
        text = text.isEmpty ? "file removed" : text + "\nfile removed"
    }
    public let receipt: Receipt
    public let parent: String?
    public let request_id: UUID?
    /// The request this row answered, for an answer given on its card.
    public internal(set) var answered: Answered?
    public private(set) var display_ack: Bool?
    private(set) var attachments: MediaList?
    public struct Answered: Decodable, Equatable {
        let title: String
        let done: Bool
        public var line: String { (done ? "Marked done: " : "Answer to: ") + title }
    }
    /// The service writes "Done" for a press without a note, which the line above it already says.
    public var words: String { answered?.done == true && text == "Done" ? "" : text }
    public var media: Media? { attachments?.item }
    public var mediaUnavailable: Bool { attachments?.unavailable == true }
    public var requiresDisplay: Bool {
        direction == .employee && kind == .message && display_ack == true
    }
}

func valid(_ token: String) -> Bool {
    (1...256).contains(token.utf8.count) && token.utf8.allSatisfy {
        switch $0 {
        case 48...57, 65...90, 97...122, 45, 95: true
        default: false
        }
    }
}

public struct ChatPage<Row: Identifiable & Decodable> where Row.ID == String {
    private struct Payload: Decodable {
        let path: String
        let cursor, older: String?
        let rows: [Row]
    }

    let path: String
    // IDs in the original cursor chain, excluding rows promoted by a poll.
    private var snapshotIDs = Set<String>()

    mutating func refresh(_ page: Self) {
        // A complete result is authoritative, including an empty collection.
        guard page.older != nil, !rows.isEmpty else {
            self = page
            return
        }
        let fresh = Set(page.rows.map(\.id))
        rows = page.rows + rows.filter { !fresh.contains($0.id) }
        // A chat left open for days: drop what polling piled up and start again from the newest page.
        // Not once an older page was fetched, which would take away what he is reading.
        if pageCount == 1, rows.count > Self.piled { self = page }
    }

    static var piled: Int { 500 }

    private(set) var pageCount = 0
    private var seen = Set<String>()
    public private(set) var rows = [Row]()
    public private(set) var older: String?

    init(path: String, using read: (String) throws -> Data) throws {
        self.path = path
        try append(read(path))
    }

    public mutating func more(using read: (String) throws -> Data) throws {
        guard let older else { return }
        try append(read(path + "?older=" + older))
    }

    private mutating func append(_ data: Data) throws {
        guard let page = try? JSONDecoder().decode(Payload.self, from: data),
              page.path == path, page.cursor == older,
              page.rows.count <= 100, page.rows.allSatisfy({ valid($0.id) }),
              Set(page.rows.map(\.id)).count == page.rows.count,
              snapshotIDs.isDisjoint(with: page.rows.map(\.id))
        else { throw ChatError.invalid }
        if let next = page.older {
            guard valid(next), !page.rows.isEmpty, seen.insert(next).inserted else {
                throw ChatError.invalid
            }
        }
        pageCount += 1
        older = page.older
        // A poll can overlap rows not yet loaded from the original snapshot.
        let visible = Set(rows.map(\.id))
        snapshotIDs.formUnion(page.rows.map(\.id))
        rows += page.rows.filter { !visible.contains($0.id) }
    }
}

extension ChatPage where Row == ChatMessage {
    mutating func markRemoved(_ row: ChatMessage) {
        guard let index = rows.firstIndex(of: row) else { return }
        rows[index].markRemoved()
    }
}

public struct ChatSample {
    private let responses: [String: Data]

    public static func load() throws -> Self {
        guard let url = Bundle.deskResources.url(forResource: "chat-v1", withExtension: "json"),
              let fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        else { throw ChatError.invalid }
        return try Self(responses: fixture.mapValues { try JSONSerialization.data(withJSONObject: $0) })
    }

    public func read(_ path: String) throws -> Data {
        guard let data = responses[path],
              let response = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let status = response["status"] as? Int,
              let body = response["body"] as? [String: Any] else { throw ChatError.unavailable }
        guard status == 200 else { throw ChatError(status: status) }
        return try JSONSerialization.data(withJSONObject: body)
    }

    public func employees() throws -> ChatPage<ChatEmployee> {
        try ChatPage(path: "/api/v1/chat/employees", using: read)
    }

    public func history(_ employee: String) throws -> ChatPage<ChatMessage> {
        try ChatPage(path: "/api/v1/chat/\(employee)/timeline", using: read)
    }
}

extension ChatMessage.Direction {
    public func turn(after previous: Self?) -> (header: Bool, divider: Bool, right: Bool) {
        (previous != self, previous != nil && previous != self, self == .human)
    }
}

extension ChatMessage.Receipt {
    public func visible(from sender: ChatMessage.Direction, next: ChatMessage.Direction?) -> Bool {
        self == .failed || next != sender
    }
}
