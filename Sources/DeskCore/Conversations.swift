import Foundation

public enum DeskSection { case chat, admin }

public struct Conversations {
    public var section: DeskSection = .chat
    public private(set) var employees: ChatPage<ChatEmployee>
    public private(set) var employee: ChatEmployee?
    public private(set) var threads: ChatPage<ChatThread>?
    public private(set) var thread: ChatThread?
    public private(set) var history: ChatPage<ChatMessage>?
    // Local to the open thread; not a server read receipt.
    public private(set) var replyBadges = Set<String>()
    public var timeline: [ChatMessage] { Array((history?.rows ?? []).reversed()) }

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
        threads = nil
        thread = nil
        history = nil
        threads = try sample.threads(id)
        try selectThread(threads?.rows.first?.id)
    }

    public mutating func selectThread(_ id: String?) throws {
        guard let id else {
            thread = nil
            history = nil
            return
        }
        guard let employee, let next = threads?.rows.first(where: { $0.id == id }) else {
            throw ChatError.invalid
        }
        thread = next
        history = nil
        history = try sample.history(employee.id, id)
    }

    public mutating func moreEmployees() throws { let sample = try sample; try employees.more(using: sample.read) }
    public mutating func moreThreads() throws { let sample = try sample; try threads?.more(using: sample.read) }
    public mutating func moreHistory() throws { let sample = try sample; try history?.more(using: sample.read) }
}

public enum ChatRead: Equatable {
    case start, poll, employee(String), thread(String?)
    case moreEmployees, moreThreads, moreHistory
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
            next.threads = try await first("/api/v1/chat/\(id)/threads", read)
            return try await load(.thread(next.threads?.rows.first?.id), from: next, using: read)
        case .thread(let id):
            next.replyBadges.removeAll()
            next.thread = nil
            next.history = nil
            if let id {
                guard let index = next.threads, let row = index.rows.first(where: { $0.id == id })
                else { throw ChatError.invalid }
                next.thread = row
                next.history = try await first(index.path + "/" + id, read)
            }
        case .poll:
            if let previous = next.threads {
                let index = try await refreshed(previous, read)
                next.threads = index
                if let updated = index.rows.first(where: { $0.id == next.thread?.id }) {
                    next.thread = updated
                }
            }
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
        case .moreEmployees:
            next.employees = try await more(next.employees, read)
        case .moreThreads:
            if let page = next.threads { next.threads = try await more(page, read) }
        case .moreHistory:
            if let page = next.history { next.history = try await more(page, read) }
        case .start: throw ChatError.invalid
        }
        return next
    }
}
