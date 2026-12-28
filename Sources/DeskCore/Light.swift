import Foundation

public struct EmployeeLight {
    public enum State: String, CaseIterable {
        case needs = "Needs you"
        case off = "Off"
        case impaired = "Partly off"
        case busy = "Busy"
        case free = "Free"
        case unavailable = "Status unavailable"

        public static var legend: [State] { allCases.filter { $0 != .unavailable } }
    }
    public let state: State
    public let label: String
    init(_ state: State, _ label: String) {
        self.state = state
        self.label = state == .unavailable ? state.rawValue : state.rawValue + " · " + label
    }
}

public struct SidebarLights {
    private let members: [String: TeamSnapshot.Member]
    private let needs: Set<String>

    public init(_ inbox: Inbox?) {
        members = Dictionary(uniqueKeysWithValues: (inbox?.team?.members ?? []).map { ($0.employee_id, $0) })
        needs = Set(inbox?.needs_you.compactMap(\.employee_id) ?? [])
    }

    public func light(for person: ChatEmployee, at now: Date) -> EmployeeLight {
        let unknown = EmployeeLight(.unavailable, "Status unavailable")
        if needs.contains(person.id) { return EmployeeLight(.needs, "Waiting on your answer") }
        guard let row = members[person.id] else { return unknown }

        switch row.health {
        case "down": return EmployeeLight(.off, "Worker down")
        case "retired": return EmployeeLight(.off, "Retired")
        case "paused": return EmployeeLight(.impaired, "Paused")
        case "limit": return EmployeeLight(.impaired, "Daily limit reached")
        case "quarantine": return EmployeeLight(.impaired, "Routine quarantined")
        case "route": return EmployeeLight(.impaired, "Channel failure")
        case "up": break
        case nil:
            // Older engines can confirm individual faults, not overall health.
            switch (row.state, row.reason) {
            case ("blocked", "Worker down"): return EmployeeLight(.off, "Worker down")
            case ("blocked", "Paused"): return EmployeeLight(.impaired, "Paused")
            case ("blocked", "Daily limit reached"): return EmployeeLight(.impaired, "Daily limit reached")
            default: break
            }
        default: return unknown
        }
        if let activity = person.activity(at: now) { return EmployeeLight(.busy, activity) }
        if row.state == "working" { return EmployeeLight(.busy, "Working") }
        guard row.health == "up", row.state == "waiting", row.questions_state == "ok",
              row.needs_count == 0 else { return unknown }
        return EmployeeLight(.free, "Idle")
    }
}
