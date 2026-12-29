import Foundation

public struct Inbox: Decodable {
    // Live editors are keyed by row ID across both answerable sections.
    func containsUniqueTarget(_ item: Item) -> Bool {
        (needs_you + you_could).filter { $0.id == item.id } == [item]
    }

    // Identity is local to one decoded snapshot, even when as_of is absent.
    private enum CodingKeys: String, CodingKey { case team, questions_incomplete, as_of, needs_you, worth_noticing, blockers, you_could }
    private let questions_incomplete: Bool?
    public var questionsIncomplete: Bool { questions_incomplete == true }
    public func shelfWarning(for employee: String) -> String? {
        let incomplete = "Questions may be incomplete"
        guard let row = teamRows?.first(where: { $0.id == employee }),
              let state = row.member.questions_state else {
            // Legacy snapshots do not report per-employee coverage.
            return questions_incomplete == nil ? nil : incomplete
        }
        switch state {
        case "ok": return nil
        case "refused", "error", "not_shared": return row.needsLabel(readFailed: false)
        default: return incomplete
        }
    }

    /// The same in one line for the chat. Without it a missing request would look like none.
    public func shelfNote(for employee: String, name: String) -> String? {
        guard shelfWarning(for: employee) != nil else { return nil }
        let state = teamRows?.first { $0.id == employee }?.member.questions_state
        return state == "not_shared" ? "\(name)’s requests don’t show here"
            : "Can’t check whether \(name) needs you right now"
    }

    let team: TeamSnapshot?
    public let snapshotID = UUID()

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        team = try fields.decodeIfPresent(TeamSnapshot.self, forKey: .team)
        as_of = try fields.decodeIfPresent(String.self, forKey: .as_of)
        worth_noticing = try fields.decode([Item].self, forKey: .worth_noticing)
        blockers = try fields.decode([Item].self, forKey: .blockers)

        // v2: the marker's presence, not its value, makes both sections
        // read-only. Reject malformed markers instead of falling back to v1.
        let v2 = fields.contains(.questions_incomplete)
        questions_incomplete = v2 ? try fields.decode(Bool.self, forKey: .questions_incomplete) : nil
        func questions(_ key: CodingKeys) throws -> [Item] {
            var rows = try fields.decode([Item].self, forKey: key)
            for index in rows.indices { rows[index].readOnly = v2 }
            return rows
        }
        needs_you = try questions(.needs_you)
        you_could = try questions(.you_could)
    }

    func validated() throws -> Self {
        var seen = Set<String>()
        func check(_ rows: [Item], kinds: Set<String>) throws {
            for row in rows {
                guard kinds.contains(row.ref.kind), !row.id.isEmpty, seen.insert(row.id).inserted else {
                    throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid inbox row"))
                }
            }
        }
        try check(needs_you + you_could, kinds: ["question"])
        try check(worth_noticing, kinds: ["work", "notice"])
        try check(blockers, kinds: ["work"])
        return self
    }

    public let as_of: String?
    public let needs_you, worth_noticing, blockers, you_could: [Item]
}

public struct Item: Decodable, Identifiable, Equatable {
    public struct Reference: Decodable, Equatable {
        public let kind, id: String
        public let project: String?
    }

    public let id, employee, home, title: String
    public private(set) var employee_id: String?
    public private(set) var body: String?
    public let timestamp: String?
    public let ref: Reference
    public let waiting_for, since, wake_at: String?
    public let on_whom: [String]?

    // Local permission participates in equality so stale v1 taps cannot
    // open an otherwise identical v2 card.
    private enum CodingKeys: String, CodingKey {
        case id, employee, home, title, employee_id, body, timestamp, ref, waiting_for, since, wake_at, on_whom
        case answer, approval, toDo = "do", request
    }
    // What this card may offer. Older services say nothing, which means none of it.
    private(set) var answer, approval, toDo: Bool?
    /// Only on an approval that can be decided here.
    public private(set) var request: ApprovalRequest?
    public fileprivate(set) var readOnly = false

    /// The card's title. What an approval allows is never shortened.
    public var heading: String {
        guard canApprove, let first = body?.components(separatedBy: .newlines).first, !first.isEmpty else { return title }
        return first
    }

    /// The request after its heading. A shortened title is repeated in full.
    public var details: String? {
        guard let body else { return nil }
        let title = heading
        let lines = body.components(separatedBy: .newlines)
        let short = title.hasSuffix("…"), start = short ? String(title.dropLast()) : title
        let rest = lines.firstIndex { $0.contains(start) }
            .map { lines[($0 + (short ? 0 : 1))...].joined(separator: "\n") } ?? body
        let text = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    public var waitStart: String { since ?? "Unknown" }
}

public struct Sample: Decodable {
    public let inbox: Inbox
    public let question: Question
    let post, receipt, error: [String: String]

    public static func load() throws -> Sample {
        guard let url = Bundle.deskResources.url(forResource: "fixture-r1", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }
}

extension Item {
    public var canAnswer: Bool { !readOnly && validQuestionTarget }

    /// Answer on the card itself. The service checks again. An approval has its own buttons (`canApprove`).
    public var canReply: Bool {
        readOnly && answer == true && approval != true && validQuestionTarget && employee_id.map(valid) == true
    }
    public var asksToDo: Bool { canReply && toDo == true }
    public var needsApproval: Bool { approval == true }

    var validQuestionTarget: Bool {
        ref.kind == "question" && [home, ref.id].allSatisfy { part in
            !part.isEmpty && part != "." && part != ".." &&
            part.utf8.allSatisfy { byte in
                switch byte {
                case 48...57, 65...90, 97...122, 45, 46, 95, 126: true
                default: false
                }
            }
        }
    }
}
