import Foundation
import SwiftUI

/// Keep unloaded pages in their saved slots. Only the current roster supplies rows.
public struct DMOrder<Person: Identifiable> where Person.ID == String {
    private let ids: [String]
    public let people: [Person]

    public init(_ roster: [Person], saved: Data) {
        let previous = (try? JSONDecoder().decode([String].self, from: saved)) ?? []
        var seen = Set<String>()
        let order = (previous + roster.map(\.id)).filter { seen.insert($0).inserted }
        let lookup = Dictionary(roster.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        ids = order
        people = order.compactMap { lookup[$0] }
    }

    public var data: Data { (try? JSONEncoder().encode(ids)) ?? Data() }

    public func moving(_ indices: IndexSet, to destination: Int) -> Data {
        var visible = people.map(\.id)
        let loaded = Set(visible)
        visible.move(fromOffsets: indices, toOffset: destination)
        var next = visible.makeIterator()
        let updated = ids.map { loaded.contains($0) ? (next.next() ?? $0) : $0 }
        return (try? JSONEncoder().encode(updated)) ?? data
    }
}
