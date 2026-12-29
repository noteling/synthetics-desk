import Foundation

public struct EmployeeDirectory {
    public struct Row: Identifiable {
        public let person: ChatEmployee
        public var id: String { person.id }
        /// Below the name, one line each.
        public let detail: String?
        /// The full ID of someone who shares a name, for the tooltip.
        public let fullID: String?
        public let unread: Bool
    }

    public let rows: [Row]
    public let jump: String?

    public init(_ people: [ChatEmployee], query: String, more: Bool, unread: Set<String>) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let groups = Dictionary(grouping: people) { $0.name.folding(options: options, locale: .current) }
        rows = people.compactMap { person in
            guard term.isEmpty || person.name.range(of: term, options: options, locale: .current) != nil
            else { return nil }
            let key = person.name.folding(options: options, locale: .current)
            let same = (groups[key] ?? []).map(\.id)
            let detail = [person.unreachable ? "Can’t be reached" : nil, Self.short(person.id, among: same)]
                .compactMap { $0 }.joined(separator: "\n")
            return Row(person: person, detail: detail.isEmpty ? nil : detail,
                       fullID: same.count > 1 ? person.id : nil,
                       unread: unread.contains(person.id))
        }
        // Don't guess when another page could contain a second match.
        jump = !term.isEmpty && !more && rows.count == 1 ? rows.first?.id : nil
    }

    /// Just enough of the ID to tell people with one name apart. Nil when nobody shares it.
    private static func short(_ id: String, among same: [String]) -> String? {
        guard same.count > 1 else { return nil }
        func bare(_ id: String) -> Substring { id.hasPrefix("employee-") ? id.dropFirst(9) : id[...] }
        let mine = bare(id), others = same.filter { $0 != id }.map(bare)
        let length = (8...max(8, mine.count)).first { n in !others.contains { $0.prefix(n) == mine.prefix(n) } }
        return length.map { String(mine.prefix($0)) } ?? id
    }
}
