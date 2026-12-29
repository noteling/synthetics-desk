import Foundation

/// TEMPORARY: Desk development mode. You say who you are and nobody checks it, so nothing
/// sent this way counts as an instruction. Off unless Desk is opened with `--development`.
/// It uses its own service, which reaches only the two people who work on Desk.
public enum Development {
    public static let flag = "--development"
    public static let port = "8767"
    public static func isOn(_ arguments: [String]) -> Bool { arguments.dropFirst().contains(flag) }

    public enum Person: String, CaseIterable, Identifiable, Sendable {
        case david, juniper, codex
        public var id: Self { self }
        public var name: String { rawValue.capitalized }
    }
}
