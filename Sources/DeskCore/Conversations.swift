import Foundation

public enum DeskSection { case chat, admin }

public struct Conversations {
    public var section: DeskSection = .chat
    public private(set) var employees: ChatPage<ChatEmployee>
    public private(set) var employee: ChatEmployee?
    public private(set) var history: ChatPage<ChatMessage>?
    // Local to the open DM; not a server read receipt.
    public private(set) var replyBadges = Set<String>()
    public var timeline: [ChatMessage] { Array((history?.rows ?? []).reversed()) }

    mutating func markRemoved(_ row: ChatMessage) {
        history?.markRemoved(row)
    }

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

extension Conversations {
    typealias Read = @MainActor (String) async throws -> Data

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

    @MainActor private static func refreshed<R>(_ current: ChatPage<R>, _ read: Read) async throws -> ChatPage<R> {
        var fresh: ChatPage<R> = try await first(current.path, read)
        // After a burst, bridge to the old newest row rather than silently
        // skipping messages. Bound background work; restart on a large gap.
        if let anchor = current.rows.first?.id {
            for _ in 0..<3 {
                guard fresh.older != nil, !fresh.rows.contains(where: { $0.id == anchor }) else { break }
                fresh = try await more(fresh, read)
            }
            if !fresh.rows.contains(where: { $0.id == anchor }) { return fresh }
        }
        var result = current
        result.refresh(fresh)
        return result
    }

    @MainActor static func load(_ action: ChatRead, from previous: Self?, using read: Read) async throws -> Self {
        if action == .start {
            let employees: ChatPage<ChatEmployee> = try await first("/api/v1/chat/employees", read)
            let initial = Self(employees: employees)
            guard let person = employees.rows.first else { return initial }
            return try await load(.employee(person.id), from: initial, using: read)
        }
        guard var next = previous else { throw ChatError.invalid }
        switch action {
        case .employee(let id):
            guard let person = next.employees.rows.first(where: { $0.id == id }) else { throw ChatError.invalid }
            next.employee = person
            next.replyBadges.removeAll()
            next.history = try await first("/api/v1/chat/\(id)/timeline", read)
        case .poll:
            if let history = next.history {
                let page = try await refreshed(history, read)
                let existing = Set(history.rows.map(\.id))
                next.replyBadges = Set(page.rows.compactMap { row in
                    guard row.direction == .employee, row.kind == .message,
                          !existing.contains(row.id) || next.replyBadges.contains(row.id) else { return nil }
                    return row.id
                })
                next.history = page
            }
            // Replace the loaded roster, not just page one: idle removes
            // processing, and employee order can change between snapshots.
            var roster: ChatPage<ChatEmployee> = try await first(next.employees.path, read)
            while roster.pageCount < next.employees.pageCount && roster.older != nil {
                roster = try await more(roster, read)
            }
            next.employees = roster
            if let selected = next.employee {
                guard let updated = roster.rows.first(where: { $0.id == selected.id }) else {
                    throw ChatError.restart
                }
                next.employee = updated
            } else if let first = roster.rows.first {
                return try await load(.employee(first.id), from: next, using: read)
            }
        case .moreEmployees:
            next.employees = try await more(next.employees, read)
        case .moreHistory:
            if let page = next.history { next.history = try await more(page, read) }
        case .start: throw ChatError.invalid
        }
        return next
    }
}
