import Foundation

package struct HistoryScope: Equatable, Codable, Sendable {
    package struct Pair: Equatable, Codable, Sendable {
        package let home, employee: String
        package init(home: String, employee: String) {
            self.home = home
            self.employee = employee
        }
    }
    package let installation, generation, owner: String
    package let pairs: [Pair]

    package init(installation: String, generation: String, owner: String, pairs: [Pair]) {
        self.installation = installation
        self.generation = generation
        self.owner = owner
        self.pairs = pairs
    }

    package var valid: Bool {
        let ids = [installation, generation, owner] + pairs.flatMap { [$0.home, $0.employee] }
        return !pairs.isEmpty &&
            Set(pairs.map(\.home)).count == pairs.count &&
            Set(pairs.map(\.employee)).count == pairs.count &&
            ids.allSatisfy {
                (1...256).contains($0.utf8.count) && $0.utf8.allSatisfy { (32...126).contains($0) }
            }
    }
}

/// Immutable installer artifact, never supplied by the request.
package enum HistoryAssignment {
    private struct Record: Codable {
        let scope: HistoryScope
        let version: Int
    }
    private static let limit = 65536

    package static func encode(_ scope: HistoryScope) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard scope.valid, let raw = try? encoder.encode(Record(scope: scope, version: 1)),
              raw.count <= limit else { return nil }
        return raw
    }

    package static func decode(_ raw: Data) -> HistoryScope? {
        guard raw.count <= limit, let record = try? JSONDecoder().decode(Record.self, from: raw),
              encode(record.scope) == raw else { return nil }
        return record.scope
    }
}
