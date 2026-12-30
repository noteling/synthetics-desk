import Foundation

public enum DeskSection { case chat, admin, settings }

public struct Conversations {
    public var section: DeskSection = .chat
    public private(set) var employees: ChatPage<ChatEmployee>
    public private(set) var employee: ChatEmployee?
    /// Whoever was open and isn't on the list any more. Nobody else opens by themselves: what he is typing would go
    /// to the wrong person.
    public private(set) var left: ChatEmployee?
    public private(set) var history: ChatPage<ChatMessage>?
    // Local to the open DM; not a server read receipt.
    public private(set) var replyBadges = Set<String>()
    public var timeline: [ChatMessage] { Array((history?.rows ?? []).reversed()) }

    mutating func markRemoved(_ row: ChatMessage) {
        history?.markRemoved(row)
    }

    // Chats opened earlier in this session. Memory only; gone with the session.
    private var visited = [String: ChatPage<ChatMessage>]()

    private let source: ChatSample?
    private var sample: ChatSample {
        get throws {
            guard let source else { throw ChatError.invalid }
            return source
        }
    }

    private init(employees: ChatPage<ChatEmployee>) {
        source = nil
        self.employees = employees
    }

    public init(sample: ChatSample) throws {
        source = sample
        employees = try sample.employees()
        if let first = employees.rows.first { try selectEmployee(first.id) }
    }

    public mutating func selectEmployee(_ id: String) throws {
        guard let next = employees.rows.first(where: { $0.id == id }) else { throw ChatError.invalid }
        employee = next
        replyBadges.removeAll()
        history = nil
        history = try sample.history(id)
    }

    public mutating func moreEmployees() throws { let sample = try sample; try employees.more(using: sample.read) }
    public mutating func moreHistory() throws { let sample = try sample; try history?.more(using: sample.read) }
}

public enum ChatRead: Equatable {
    case start, poll, employee(String)
    case moreEmployees, moreHistory
}

// People and messages are read separately: with several employees the list takes
// seconds, and neither a click nor a new message may wait for it.
extension Conversations {
    typealias Read = @MainActor (String) async throws -> Data
    typealias People = ChatPage<ChatEmployee>
    typealias History = ChatPage<ChatMessage>

    init(people: People, replacing previous: Self?) {
        self.init(employees: people)
        let kept = previous?.employee.flatMap { old in people.rows.first { $0.id == old.id } }
        employee = kept ?? people.rows.first
        // Keep showing what was loaded until the fresh first page arrives.
        if kept != nil { history = previous?.history }
    }

    /// Select at once. An already loaded chat shows while its refresh runs;
    /// otherwise history stays nil, which means loading, never "no messages".
    mutating func show(_ id: String) throws {
        guard let next = employees.rows.first(where: { $0.id == id }) else { throw ChatError.invalid }
        if let employee { visited[employee.id] = history }
        employee = next
        left = nil
        replyBadges.removeAll()
        history = visited[id]
    }

    mutating func replace(history page: History) {
        if let history {
            let existing = Set(history.rows.map(\.id))
            replyBadges = Set(page.rows.compactMap { row in
                guard row.direction == .employee, row.kind == .message,
                      !existing.contains(row.id) || replyBadges.contains(row.id) else { return nil }
                return row.id
            })
        }
        history = page
    }

    mutating func replace(people page: People) throws {
        if let open = employee ?? left {
            if let updated = page.rows.first(where: { $0.id == open.id }) {
                employee = updated
                left = nil
            } else if employee != nil {
                // Someone new can also have moved them to a page that isn't loaded.
                guard page.older == nil else { throw ChatError.restart }
                left = open
                employee = nil
                history = nil
                replyBadges.removeAll()
            }
        } else {
            employee = page.rows.first
        }
        let ids = Set(page.rows.map(\.id))
        visited = visited.filter { ids.contains($0.key) }
        employees = page
    }

    @MainActor private static func first<R>(_ path: String, _ read: Read) async throws -> ChatPage<R> {
        let data = try await read(path)
        return try ChatPage(path: path) { _ in data }
    }

    @MainActor private static func more<R>(_ page: ChatPage<R>, _ read: Read) async throws -> ChatPage<R> {
        guard let cursor = page.older else { return page }
        let data = try await read(page.path + "?older=" + cursor)
        var next = page
        try next.more { _ in data }
        return next
    }

    @MainActor static func people(using read: Read) async throws -> People {
        try await first("/api/v1/chat/employees", read)
    }

    // Replace the loaded roster, not just page one: idle removes
    // processing, and employee order can change between snapshots.
    @MainActor func refreshedPeople(using read: Read) async throws -> People {
        var roster: People = try await Self.first(employees.path, read)
        while roster.pageCount < employees.pageCount && roster.older != nil {
            roster = try await Self.more(roster, read)
        }
        return roster
    }

    @MainActor func morePeople(using read: Read) async throws -> People {
        try await Self.more(employees, read)
    }

    @MainActor func olderHistory(using read: Read) async throws -> History? {
        guard let history else { return nil }
        return try await Self.more(history, read)
    }

    /// From the first page when nothing is loaded yet or `fresh` is asked for.
    @MainActor func refreshedHistory(fresh: Bool = false, using read: Read) async throws -> History? {
        guard let employee else { return nil }
        var page: History = try await Self.first("/api/v1/chat/\(employee.id)/timeline", read)
        guard !fresh, let current = history else { return page }
        // After a burst, bridge to the old newest row rather than silently
        // skipping messages. Bound background work; restart on a large gap.
        if let anchor = current.rows.first?.id {
            for _ in 0..<3 {
                guard page.older != nil, !page.rows.contains(where: { $0.id == anchor }) else { break }
                page = try await Self.more(page, read)
            }
            if !page.rows.contains(where: { $0.id == anchor }) { return page }
        }
        var result = current
        result.refresh(page)
        return result
    }
}
