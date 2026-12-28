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
    }
    public fileprivate(set) var readOnly = false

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
