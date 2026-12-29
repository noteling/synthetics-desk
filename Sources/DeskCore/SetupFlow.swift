import Foundation
import Observation

/// Set Up in the app: find Synthetics, show the plan, then do exactly that plan after a click.
@MainActor @Observable public final class SetupFlow {
    public enum Step: Equatable {
        case looking
        /// Employees run on more than one Synthetics; the owner says which one runs Desk.
        case which([Installed])
        /// Employees here have different owners.
        case owner([String])
        /// `note`: why this plan is shown again.
        case plan(SetupPlan, note: String?)
        case working(SetupPlan)
        case stopped(String)
        /// Done, but these only show up after their first start.
        case waiting([String])
    }

    /// Nil while the setup sheet is closed.
    public private(set) var step: Step?
    public var busy: Bool { if case .working? = step { true } else { false } }

    private let find: @Sendable () async -> [Installed]
    private let command: @Sendable (Installed, SetupCommand.Choice) -> SetupCommand
    private var installed: Installed?
    private var choice = SetupCommand.Choice()
    /// An answer to an older question, or to a closed sheet, changes nothing.
    private var asked = UUID()
    /// A setup that ends the login was started and didn't finish. The engine's next plan can't say so any more.
    private var loginLost = false

    public convenience init(app: String) {
        self.init(folder: URL.applicationSupportDirectory.appending(path: app))
    }

    convenience init(folder: URL, finder: InstalledFinder = InstalledFinder()) {
        self.init(find: { Self.candidates(finder.find(), saved: try? Connector(folder: folder).setup()) },
                  command: { SetupCommand(installed: $0, choice: $1, folder: folder) })
    }

    init(find: @escaping @Sendable () async -> [Installed],
         command: @escaping @Sendable (Installed, SetupCommand.Choice) -> SetupCommand) {
        self.find = find
        self.command = command
    }

    /// The one Desk already uses is not asked about again, as long as employees still run on it.
    nonisolated static func candidates(_ found: [Installed], saved: Connector.Setup?) -> [Installed] {
        guard let saved else { return found }
        let old = Installed(python: saved.python, package: saved.package, root: saved.root)
        return found.first { $0.id == old.id }.map { [$0] } ?? (found.isEmpty ? [old] : found)
    }

    /// The Set Up button. It only looks; nothing changes before `apply`.
    public func open() async {
        guard !busy else { return }
        choice = .init()
        installed = nil
        let mine = begin()
        let found = await find()
        guard mine == asked else { return }
        switch found.count {
        case 0: step = .stopped("Desk found no employees it can use on this Mac. Create your first employee, then check again. If you already have some, ask whoever gave you Desk.")
        case 1: await choose(found[0])
        default: step = .which(found)
        }
    }

    public func choose(_ one: Installed) async {
        guard !busy else { return }
        installed = one
        await look()
    }

    public func choose(owner: String) async {
        guard !busy else { return }
        choice.human = owner
        await look()
    }

    /// Turns approving in Desk on or off in the plan. Nothing changes until Set Up is chosen.
    public func allowApprovals(_ on: Bool) async {
        guard case .plan? = step else { return }
        choice.approvals = on
        await look()
    }

    public func close() {
        guard !busy else { return }
        asked = UUID()
        step = nil
    }

    /// Desk has a login that was made after all that.
    public func connected() { loginLost = false }

    /// For the test that measures the sheet.
    func show(_ step: Step) { self.step = step }

    private func begin() -> UUID {
        asked = UUID()
        step = .looking
        return asked
    }

    private func look(note: String? = nil) async {
        guard let installed else { return }
        let mine = begin()
        let answer = await command(installed, choice).plan()
        guard mine == asked else { return }
        switch answer {
        case .ok(var plan):
            if loginLost { plan.signs_out = true }
            step = .plan(plan, note: note)
        case .refused(let refusal):
            if refusal.code == "several_owners", let owners = refusal.owners, !owners.isEmpty { step = .owner(owners) }
            else { step = .stopped(refusal.words) }
        case .tooOld:
            step = .stopped("Your Synthetics is too old to be set up from the app. Update Synthetics, then check again.")
        case .notStarted, .unknown:
            step = .stopped("Desk couldn’t get an answer from Synthetics on this Mac. Check again. If it keeps happening, Synthetics may need to be installed again.")
        }
    }

    /// Does exactly the plan on screen. Returns that plan when it's done, so Desk can connect.
    public func apply() async -> SetupPlan? {
        guard case .plan(let plan, _)? = step, let installed else { return nil }
        step = .working(plan)
        switch await command(installed, choice).apply(plan) {
        case .ok(let done):
            let late = done.employees.filter { !$0.started }.map(\.name)
            step = late.isEmpty ? nil : .waiting(late)
            loginLost = false
            return plan
        case .refused(let refusal) where refusal.code == "plan_changed":
            step = nil
            await look(note: "Something changed, so nothing was done. This is the new plan.")
        case .refused(let refusal):
            if refusal.unchanged != true, plan.signs_out { loginLost = true }
            step = .stopped(refusal.words + (refusal.unchanged == true ? " Nothing was changed."
                                                : " Setup isn’t finished: check again to finish it."))
        case .notStarted:
            step = .stopped("Desk couldn’t start Synthetics on this Mac. Nothing was changed. Check again.")
        case .tooOld, .unknown: // It had the commands a moment ago, so nobody knows how far it got.
            if plan.signs_out { loginLost = true }
            step = .stopped("Desk didn’t get an answer, so it doesn’t know whether setup finished. Check again to see what’s left to do.")
        }
        return nil
    }
}
