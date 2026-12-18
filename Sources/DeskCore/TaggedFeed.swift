import Foundation

/// Offline illustration only. Candidates are synthetic, already scoped,
/// distinct and ordered. Never send raw candidates to a paired client.
public struct TaggedFeed {
    enum Source: String, Decodable { case done, topic, question, message }

    public struct Entry: Decodable, Identifiable {
        public let id, author: String
        let source: Source
        let text: String

        public var origin: String {
            switch source {
            case .done: "Completed work"
            case .topic: "Board topic"
            case .question: "Optional question"
            case .message: "Message"
            }
        }

        public var title: String? {
            let first = text.prefix { !$0.isNewline }
            let prefix: String
            switch source {
            case .message: return nil
            case .done: prefix = ""
            case .topic: prefix = "[notice] "
            case .question: prefix = "[suggest] "
            }
            guard first.hasPrefix(prefix) else { return nil }
            let label = first.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            guard !label.isEmpty, prefix.isEmpty || !label.hasPrefix("[") else { return nil }
            return label
        }
    }

    public let notices, suggestions: [Entry]

    init(entries: [Entry]) {
        let visible = entries.filter { $0.title != nil }
        notices = Array(visible.filter { $0.source != .question }.prefix(50))
        suggestions = visible.filter { $0.source == .question }
    }

    public static func load() throws -> Self {
        guard let url = Bundle.deskResources.url(forResource: "tags", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return Self(entries: try JSONDecoder().decode([Entry].self, from: Data(contentsOf: url)))
    }
}
