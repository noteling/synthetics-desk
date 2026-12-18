import Foundation

public struct BlockerSnapshot {
    public enum Filter: Hashable {
        case all, scheduled, unassigned, person(String)
    }

    public let as_of: String?
    private let items: [Item]

    public var people: [String] {
        Set(items.flatMap { $0.on_whom ?? [] }).sorted()
    }

    public func rows(_ filter: Filter) -> [Item] {
        items.filter { item in
            let people = item.on_whom ?? []
            switch filter {
            case .all: return true
            case .scheduled: return item.wake_at != nil
            case .unassigned: return people.isEmpty
            case .person(let name): return people.contains(name)
            }
        }
    }

    public init(inbox: Inbox) {
        items = inbox.blockers
        as_of = inbox.as_of
    }

    init(data: Data) throws {
        struct Slice: Decodable {
            let as_of: String?
            let blockers: [Item]
        }
        let slice = try JSONDecoder().decode(Slice.self, from: data)
        var seen = Set<String>()
        for row in slice.blockers {
            guard row.ref.kind == "work", !row.id.isEmpty, seen.insert(row.id).inserted else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid blocker"))
            }
        }
        items = slice.blockers
        as_of = slice.as_of
    }

    public static func sample() throws -> Self {
        guard let url = Bundle.deskResources.url(forResource: "blockers-v1", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try Self(data: Data(contentsOf: url))
    }
}
