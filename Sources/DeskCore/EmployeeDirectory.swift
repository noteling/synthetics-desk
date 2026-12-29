import Foundation

public struct EmployeeDirectory {
    public struct Row: Identifiable {
        public let person: ChatEmployee
        public var id: String { person.id }
        public let detail: String?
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
            let detail = [person.unreachable ? "Can’t be reached" : nil, groups[key]?.count == 1 ? nil : person.id]
                .compactMap { $0 }.joined(separator: " · ")
            return Row(person: person, detail: detail.isEmpty ? nil : detail,
                       unread: unread.contains(person.id))
        }
        // Don't guess when another page could contain a second match.
        jump = !term.isEmpty && !more && rows.count == 1 ? rows.first?.id : nil
    }
}
