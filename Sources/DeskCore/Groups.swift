import Foundation

struct GroupRecord: Identifiable, Decodable, Sendable {
    let id, name: String
    let request_id: UUID?
    let members: [String]
    let names: [String: String]
    let latest_id: String?
}

public struct DeskGroup: Identifiable, Sendable {
    let pairing: UUID
    let record: GroupRecord
    private let display: [String: String]
    public var id: String { record.id }
    public var name: String { record.name }
    public var members: [String] { record.members }
    public var requestID: UUID? { record.request_id }

    init(_ record: GroupRecord, pairing: UUID) throws {
        let ids = Set(record.members)
        guard ids.count >= 2, ids.count == record.members.count,
              ids.allSatisfy(valid), !ids.contains("human") else { throw ChatError.invalid }
        let names = Dictionary(uniqueKeysWithValues: ids.map { id in
            let name = record.names[id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (id, name.isEmpty ? "Member" : name)
        })
        display = Self.labels(names)
        self.record = record
        self.pairing = pairing
    }

    public func label(_ author: String) -> String {
        if author == "human" { return "You" }
        return display[author] ?? "Member"
    }

    public static func labels(_ names: [String: String]) -> [String: String] {
        func key(_ name: String) -> String {
            name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        }
        let buckets = Dictionary(grouping: names.keys.sorted()) { key(names[$0]!) }
        var result = names
        for (name, ids) in buckets where ids.count > 1 || name == key("You") {
            for (index, id) in ids.enumerated() {
                result[id] = names[id]! + " (\(index + 1))"
            }
        }
        return result
    }

}

public struct GroupMessage: Identifiable, Decodable, Sendable {
    public struct Delivery: Decodable, Sendable {
        public enum State: String, Decodable, Sendable { case queued, slow, delivered, unavailable, failed }
        public enum Turn: String, Decodable, Sendable { case waiting, running, passed, answered, failed }
        public let employee: String
        public let state: State
        public let turn: Turn?
    }
    public let id, time, author, text: String
    public let seq: Int
    public let parent: String?
    public let mentions: [String]
    public let request_id: UUID?
    public let delivery: [Delivery]

    func matches(_ members: Set<String>) -> Bool {
        (author == "human" || members.contains(author)) &&
        members.isSuperset(of: mentions) &&
        Set(delivery.map(\.employee)) == members && delivery.count == members.count
    }
}

public struct GroupWrite: Identifiable, Sendable {
    public enum State: Equatable, Sendable {
        case pending, notSent, rejected, unconfirmed, accepted(String)
    }
    public let id = UUID()
    public let groupID: String?
    public let content: String
    public let employees: [String]
    public internal(set) var state: State = .pending

    var endpoint: String {
        "/api/v1/chat/groups/" + (groupID.map { $0 + "/send" } ?? "create")
    }

    func payload(_ data: Data) throws -> Data {
        struct Auth: Decodable { let nonce, token: String }
        let auth = try JSONDecoder().decode(Auth.self, from: data)
        guard !auth.nonce.isEmpty, !auth.token.isEmpty else { throw ChatError.invalid }
        let creating = groupID == nil
        return try JSONSerialization.data(withJSONObject: [
            "request_id": id.uuidString, "nonce": auth.nonce, "token": auth.token,
            creating ? "name" : "text": content, creating ? "members" : "mentions": employees
        ] as [String: Any])
    }
}

public enum GroupRoute: Hashable, Sendable {
    case create, thread(String)
}

public struct GroupDraft: Equatable, Sendable {
    public var text: String
    public var people: Set<String>

    public init(text: String = "", people: Set<String> = []) {
        self.text = text
        self.people = people
    }
}

public struct GroupPanel {
    public internal(set) var groups: [DeskGroup] = []
    public internal(set) var route: GroupRoute?
    public internal(set) var messages: [GroupMessage] = []
    public internal(set) var enabled = false
    public internal(set) var problem = false
    public internal(set) var loaded = false
    var drafts: [GroupRoute: GroupDraft] = [:]

    public var draft: GroupDraft { route.flatMap { drafts[$0] } ?? GroupDraft() }
    public var selected: DeskGroup? {
        guard case .thread(let id) = route else { return nil }
        return groups.first { $0.id == id }
    }
}
