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
    let team: TeamSnapshot?
    public let snapshotID = UUID()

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
    public let timestamp: String?
    public let ref: Reference
    public let waiting_for, since, wake_at: String?
    public let on_whom: [String]?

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
    public var canAnswer: Bool {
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
