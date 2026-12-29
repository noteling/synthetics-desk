import Foundation

/// What `synthetics desk plan` says setup would do. Fields Desk doesn't know are ignored.
public struct SetupPlan: Decodable, Equatable, Sendable {
    public struct Person: Decodable, Equatable, Sendable {
        public let id, name, home: String
        public let new: Bool
    }
    public struct LeftOut: Decodable, Equatable, Sendable {
        public let home, why: String
        public var folder: String { URL(fileURLWithPath: home).lastPathComponent }
    }
    /// `apply` does exactly the plan with this ID, or nothing.
    let id: String
    public let root, human: String
    public let employees: [Person]
    public let left_out: [LeftOut]
    public let no_longer: [String]
    public let approvals, first, changes, signs_out: Bool
    /// What the owner agrees to, in the same sentences Terminal shows.
    public let can: [String]
}

struct SetupDone: Decodable, Equatable {
    struct Person: Decodable, Equatable {
        let name: String
        let started: Bool
    }
    let employees: [Person]
}

struct SetupRefusal: Decodable, Equatable {
    let code: String
    var unchanged: Bool?
    var owners: [String]?
    var root: String?

    /// Desk's own words: the ones in the reply are for Terminal.
    var words: String {
        switch code {
        case "in_session":
            "Desk was opened from an employee’s session, so it can’t set itself up. Quit Desk and open it yourself."
        case "unknown_owner": "That owner no longer has employees here."
        case "no_employees": "Desk found no employees with an owner in this folder."
        case "same_employee_twice":
            "Two folders hold the same employee. Move the copy out of your employees’ folder, then check again."
        case "other_folder":
            "Desk is already set up for the employees in \(root ?? "another folder"). That setup has to be removed first."
        case "other_setup":
            "Desk, or the older answer page, was set up here in another way. Ask whoever set it up."
        case "unreadable": "One of Desk’s own setup files can’t be read. Ask whoever gave you Desk."
        case "port_in_use":
            "Another program is using the connection Desk needs. Close it or restart the Mac, then check again."
        case "busy": "Another Desk setup is running. Wait until it’s done, then check again."
        case "start_refused":
            "macOS didn’t start Desk’s background service. Allow it in System Settings > General > Login Items, then check again."
        case "not_started":
            "The settings are saved, but Desk’s service didn’t start. Check again. If it keeps happening, ask whoever gave you Desk."
        default: "Something went wrong during setup. Check again. If it keeps happening, ask whoever gave you Desk."
        }
    }
}

/// The two commands behind Set Up, run with the Synthetics that the employees use.
struct SetupCommand: Sendable {
    enum Answer<Value: Equatable>: Equatable {
        case ok(Value)
        case refused(SetupRefusal)
        /// This Synthetics doesn't have the commands yet.
        case tooOld
        /// It couldn't be started, so nothing was done.
        case notStarted
        /// No answer that can be read. What it did is unknown.
        case unknown
    }

    struct Choice: Equatable, Sendable {
        var human: String?
        /// Nil keeps what the owner chose before.
        var approvals: Bool?
    }

    let installed: Installed
    let choice: Choice
    /// Where this app looks for connect.json, so a test copy never writes the real app's.
    let folder: URL
    var environment = ProcessInfo.processInfo.environment
    var planLimit: TimeInterval = 15
    /// Stopping, freeing the port and starting can take the service 110 seconds.
    var applyLimit: TimeInterval = 180
    /// For a trial with folders and a port of its own.
    var trial: [String] = []
    static let most = 1 << 20

    private struct Reply: Decodable {
        let v: Int
        let plan: SetupPlan?
        let done: SetupDone?
        let error: SetupRefusal?
    }

    func plan() async -> Answer<SetupPlan> {
        let answer = Self.read(await run("plan", [], limit: planLimit)) { $0.plan }
        guard case .ok(let plan) = answer else { return answer }
        return plan.id.wholeMatch(of: /[0-9a-f]{64}/) != nil && !plan.employees.isEmpty ? answer : .unknown
    }

    func apply(_ plan: SetupPlan) async -> Answer<SetupDone> {
        let answer = Self.read(await run("apply", ["--plan=" + plan.id], limit: applyLimit)) { $0.done }
        // It had the commands a moment ago, so without an answer nobody knows how far it got.
        return answer == .tooOld ? .unknown : answer
    }

    private func run(_ name: String, _ more: [String], limit: TimeInterval) async -> OwnCommand.End {
        // With "=", so no value can be read as an option.
        let chosen = (choice.human.map { ["--human=" + $0] } ?? [])
            + (choice.approvals.map { ["--approvals=" + ($0 ? "on" : "off")] } ?? [])
        return await OwnCommand(python: installed.python, package: installed.package, environment: environment)
            .run([name, "--root=" + installed.root, "--app-folder=" + folder.path] + trial + chosen + more,
                 limit: limit, most: Self.most)
    }

    private static func read<Value>(_ end: OwnCommand.End, _ value: (Reply) -> Value?) -> Answer<Value> {
        switch end {
        case .notStarted: return .notStarted
        case .lost: return .unknown
        case .exit(2, let output) where output.isEmpty: return .tooOld
        case .exit(let status, let output):
            guard let reply = try? JSONDecoder().decode(Reply.self, from: output), reply.v == 1 else { return .unknown }
            if status == 0, let value = value(reply) { return .ok(value) }
            if status == 1, let error = reply.error { return .refused(error) }
            return .unknown
        }
    }
}
