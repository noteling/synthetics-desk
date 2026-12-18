public enum DeskSection { case chat, admin }

public struct Conversations {
    public var section: DeskSection = .chat
    public private(set) var employees: ChatPage<ChatEmployee>
    public private(set) var employee: ChatEmployee?
    public private(set) var threads: ChatPage<ChatThread>?
    public private(set) var thread: ChatThread?
    public private(set) var history: ChatPage<ChatMessage>?
    public var timeline: [ChatMessage] { Array((history?.rows ?? []).reversed()) }

    private let sample: ChatSample

    public init(sample: ChatSample) throws {
        self.sample = sample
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

    public mutating func moreEmployees() throws { try employees.more(using: sample.read) }
    public mutating func moreThreads() throws { try threads?.more(using: sample.read) }
    public mutating func moreHistory() throws { try history?.more(using: sample.read) }
}
