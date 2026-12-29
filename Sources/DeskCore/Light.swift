import Foundation

public struct EmployeeLight {
    public enum State: String, CaseIterable {
        case needs = "Needs you"
        case off = "Off"
        case impaired = "Partly off"
        case busy = "Busy"
        case free = "Free"
        case checking = "Checking status…"
        case unavailable = "Status unavailable"

        public static var legend: [State] { allCases.filter { $0 != .unavailable && $0 != .checking } }
    }
    public let state: State
    public let label: String
    public private(set) var old = false
    private var reason: String
    private var age: String?

    /// The mark in words, for the top of the chat. `label` adds the detail, for a tooltip.
    public var words: String {
        let now = switch state {
        case .free: "Free"
        case .needs: "Needs you"
        case .busy: reason == "Queued" ? "Hasn’t started on your message yet" : reason
        case .impaired where reason == "Routine quarantined": "Partly off · One of its routines stopped"
        case .off, .impaired: state.rawValue + " · " + reason
        case .checking: "Checking status…"
        case .unavailable: "Can’t tell whether this person is working"
        }
        return age.map { now + " · " + $0 } ?? now
    }

    func aged(_ age: String) -> Self {
        guard state != .unavailable else { return self }
        var copy = Self(state, detail + " · " + age)
        copy.old = true
        copy.reason = reason
        copy.age = age
        return copy
    }
    private let detail: String
    init(_ state: State, _ label: String) {
        self.state = state
        detail = label
        reason = label
        self.label = [.unavailable, .checking].contains(state) ? state.rawValue : state.rawValue + " · " + label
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
        case "down": return EmployeeLight(.off, "Not running")
        case "retired": return EmployeeLight(.off, "Retired")
        case "paused": return EmployeeLight(.impaired, "Paused")
        case "limit": return EmployeeLight(.impaired, "Daily limit reached")
        case "quarantine": return EmployeeLight(.impaired, "Routine quarantined")
        // An undelivered message, however old, says nothing about whether this
        // person is working, and the owner can't act on it here.
        case "up", "route": break
        case nil:
            // Older engines can confirm individual faults, not overall health.
            switch (row.state, row.reason) {
            case ("blocked", "Worker down"): return EmployeeLight(.off, "Not running")
            case ("blocked", "Paused"): return EmployeeLight(.impaired, "Paused")
            case ("blocked", "Daily limit reached"): return EmployeeLight(.impaired, "Daily limit reached")
            default: break
            }
        default: return unknown
        }
        // Their own row can still say "waiting" while nothing of theirs can be read.
        if person.unreachable { return unknown }
        if let activity = person.activity(at: now) { return EmployeeLight(.busy, activity) }
        if row.state == "working" { return EmployeeLight(.busy, "Working") }
        guard ["up", "route"].contains(row.health), row.state == "waiting" else { return unknown }
        switch row.questions_state {
        case "ok" where row.needs_count == 0: return EmployeeLight(.free, "Idle")
        // The owner chose not to share these. That isn't a failed read.
        case "not_shared": return EmployeeLight(.free, "Idle · Questions not shared")
        default: return unknown
        }
    }
}

/// The last status read for each person. A late or failed update ages it; it doesn't erase it.
struct StatusBoard {
    // Reading everyone takes seconds and repeats after a pause. Below this it's just normal.
    static let fresh = Duration.seconds(60)

    private var people = [String: ChatEmployee]()
    private var inbox: Inbox?
    private var refused = false
    private var peopleRead, inboxRead: ContinuousClock.Instant?
    private var known = [String: (light: EmployeeLight, at: ContinuousClock.Instant)]()
    /// When a fix went through for someone. A status read before that describes how they were.
    private var fixed = [String: ContinuousClock.Instant]()

    mutating func fixed(_ id: String, at now: ContinuousClock.Instant) {
        fixed[id] = now
        known[id] = nil
    }

    mutating func update(people rows: [ChatEmployee], at read: ContinuousClock.Instant) {
        people = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        peopleRead = read
        remember()
    }

    mutating func update(inbox next: Inbox?, at read: ContinuousClock.Instant) {
        inbox = next
        inboxRead = read
        refused = false
        remember()
    }

    mutating func forgetPeople() {
        people = [:]
        peopleRead = nil
        known = [:]
    }

    mutating func forgetInbox() {
        inbox = nil
        inboxRead = nil
        refused = true
        known = [:]
    }

    // A status is as old as the older of its two sources.
    private var read: ContinuousClock.Instant? {
        guard let peopleRead, let inboxRead else { return nil }
        return min(peopleRead, inboxRead)
    }

    private mutating func remember() {
        guard let read else { return }
        let lights = SidebarLights(inbox)
        known = known.filter { people[$0.key] != nil }
        for (id, person) in people {
            let light = lights.light(for: person, at: .now)
            // The person's own row comes with the inbox, so only that read says how the fix went.
            if let change = fixed[id], inboxRead.map({ $0 < change }) ?? true { continue }
            if light.state != .unavailable {
                known[id] = (light, read)
                fixed[id] = nil
            }
        }
    }

    func light(for person: ChatEmployee, at now: ContinuousClock.Instant) -> EmployeeLight {
        let missing = EmployeeLight(.unavailable, "")
        guard let read else { return refused ? missing : EmployeeLight(.checking, "") }
        let current = SidebarLights(inbox).light(for: person, at: .now)
        if let change = fixed[person.id], current.state != .needs {
            return now < change + Self.fresh ? EmployeeLight(.checking, "") : missing
        }
        guard current.state == .unavailable else {
            return now < read + Self.fresh ? current : current.aged(Self.words(now - read))
        }
        // This person's own read failed. Allow for one bad read, then say so. Someone the list already calls
        // "Can’t be reached" gets no old "Free" beside it.
        guard !person.unreachable, let last = known[person.id], now < last.at + Self.fresh else { return missing }
        return last.light.aged("Last update failed")
    }

    func age(at now: ContinuousClock.Instant) -> String? {
        guard let read, now >= read + Self.fresh else { return nil }
        return "Status from " + Self.words(now - read)
    }

    private static func words(_ age: Duration) -> String {
        let minutes = max(1, age.components.seconds / 60)
        return minutes < 60 ? "\(minutes) min ago" : "\(minutes / 60) h ago"
    }
}
