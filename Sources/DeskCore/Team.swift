import Foundation

// A bad optional summary must not disable the inbox or chat question pins.
struct TeamSnapshot: Decodable {
    let members: [Member]?

    init(from decoder: Decoder) throws {
        var seen = Set<String>()
        guard let rows = try? [Member](from: decoder),
              rows.allSatisfy({ !$0.employee_id.isEmpty && seen.insert($0.employee_id).inserted })
        else { members = nil; return }
        members = rows
    }

    struct Member: Decodable {
        let employee_id, employee, state: String
        let health, reason, next_check, questions_state: String?
        let needs_count: Int?
        let today: Today?
        let fixes: Fixes?
    }

    struct Today: Decodable {
        let runs, unknown_cost_runs: Int
        let cost_usd: Double
        let window_start: String
    }
}

private enum Stamp { case wake, window, updated }

private func local(_ raw: String, in zone: TimeZone, style: Stamp) -> String? {
    let parser = ISO8601DateFormatter()
    if raw.contains(".") { parser.formatOptions.insert(.withFractionalSeconds) }
    guard let date = parser.date(from: raw) else { return nil }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = zone
    switch style {
    case .window: formatter.dateFormat = "EEE, MMM d, h:mm a"
    case .updated: formatter.dateFormat = "MMM d, h:mm a"
    case .wake:
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        formatter.dateFormat = calendar.component(.minute, from: date) == 0
            ? "MMM d, h a" : "MMM d, h:mm a"
    }
    return formatter.string(from: date)
}

extension Inbox {
    public func freshness(in zone: TimeZone = .current) -> String {
        guard let as_of, let stamp = local(as_of, in: zone, style: .updated)
        else { return "Update time unavailable" }
        return "Updated \(stamp)"
    }

    public var teamRows: [TeamRow]? {
        let groups = Dictionary(grouping: needs_you, by: \.employee_id)
        return team?.members?.map { TeamRow(member: $0, questions: groups[$0.employee_id] ?? []) }
    }

    public var remainingNeeds: [Item] {
        let ids = Set(team?.members?.map(\.employee_id) ?? [])
        return needs_you.filter { !ids.contains($0.employee_id ?? "") }
    }
}

public struct TeamRow: Identifiable {
    let member: TeamSnapshot.Member
    public let questions: [Item]
    public var id: String { member.employee_id }
    public var name: String { member.employee }
    public var status: String { status(in: .current) }

    // Only an explicit successful read agrees with a definitive local count.
    public func needsLabel(readFailed: Bool) -> String {
        let failure = "Couldn’t read \(name)’s questions"
        guard !readFailed else { return failure }
        switch member.questions_state {
        case "ok" where member.needs_count == questions.count:
            return "Needs you: \(questions.count)"
        case "not_shared": return "\(name)’s questions aren’t shared"
        case "refused": return failure + " · Access refused"
        case "error": return failure
        default: return "Question count unavailable"
        }
    }

    func status(in zone: TimeZone) -> String {
        switch member.state {
        case "working": return "Working"
        case "blocked":
            // The same words as the light in Chat.
            switch member.reason {
            case "Worker down": return "Off · Not running"
            case "Paused", "Daily limit reached": return "Partly off · " + member.reason!
            case "Waiting on you": return "Blocked · Waiting on you"
            default: return "Blocked"
            }
        case "waiting":
            if let wake = member.next_check, let label = local(wake, in: zone, style: .wake) {
                return "Waiting · Next check \(label)"
            }
            return "Waiting"
        default: return "Unknown"
        }
    }

    public func usage(in zone: TimeZone = .current) -> String {
        guard let day = member.today, day.runs >= 0, (0...day.runs).contains(day.unknown_cost_runs),
              day.cost_usd >= 0, let start = local(day.window_start, in: zone, style: .window)
        else { return "Runs and usage unavailable" }
        let prefix = "Since \(start) · \(day.runs) \(day.runs == 1 ? "run" : "runs") · usage "
        let unknown = day.unknown_cost_runs
        if unknown > 0 && (unknown == day.runs || day.cost_usd == 0) { return prefix + "unknown" }
        let amount = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), day.cost_usd)
        return prefix + "≈ $\(amount)" + (unknown > 0 ? " · \(unknown) unknown" : "")
    }
}
