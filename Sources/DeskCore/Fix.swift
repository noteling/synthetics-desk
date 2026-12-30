import Foundation

/// Something the owner can do about a person's status. The service decides which ones there are.
public struct Fix: Decodable, Equatable, Identifiable {
    public let action, label, text: String
    public var id: String { action }
    /// Shown while it runs. The service sends no such text, so an action this app doesn't know keeps its button's words.
    public var doing: String {
        switch action {
        case "restart": "Restarting…"
        case "raise_limit": "Raising today’s limit…"
        default: label + "…"
        }
    }

    var usable: Bool {
        !label.isEmpty && !action.isEmpty && action.utf8.allSatisfy { (97...122).contains($0) || $0 == 95 }
    }
}

/// A bad list hides the buttons, never the person's status.
struct Fixes: Decodable {
    let rows: [Fix]
    /// False when something in it was left out: then a missing Restart means nothing.
    let whole: Bool
    init(from decoder: Decoder) {
        let sent = try? [Fix](from: decoder)
        rows = (sent ?? []).filter(\.usable)
        whole = sent?.count == rows.count
    }
}

/// What the service says one fix would do now. A click is held to exactly this.
public struct FixPlan: Decodable, Equatable {
    public let title, text, confirm: String
    let seen, nonce, token: String
}

public enum FixStep: Equatable {
    case asking
    case ready(Fix, FixPlan)
    case running(Fix, FixPlan)
    /// It was sent and nobody knows whether it arrived. The same request again can't count twice.
    case unconfirmed(Fix, FixPlan)
    case said(String)
}

extension DeskSession {
    public func fixes(for employee: String) -> [Fix] {
        inbox?.team?.members?.first { $0.employee_id == employee }?.fixes?.rows ?? []
    }

    /// What the owner can do when no button does it.
    public func hint(for person: ChatEmployee) -> String? {
        guard let row = inbox?.team?.members?.first(where: { $0.employee_id == person.id }) else { return nil }
        switch row.health {
        // No Restart: the service found nothing on this Mac that starts them. Other buttons don't start anyone.
        case "down" where row.fixes?.whole != false && !fixes(for: person.id).contains { $0.action == "restart" }:
            return "\(person.name) isn’t running, and Desk can’t start it. In Terminal, start it the way you did the first time, or ask whoever set it up."
        // The service says "down", "limit" or "paused" first, so a message does wake this person.
        case "quarantine" where !person.unreachable:
            return "One of \(person.name)’s regular checks stopped. Send \(person.name) a message: that wakes them, and they can finish it."
        default: return nil
        }
    }

    public func fixStep(for employee: String) -> FixStep? { fixing[employee] }

    private struct Problem: Decodable { let message: String }

    /// Ask what the click would do. Nothing changes yet.
    public func askFix(_ fix: Fix, for employee: String) async {
        switch fixing[employee] {
        case nil, .said: break
        default: return
        }
        guard paired, valid(employee), fix.usable else { return }
        fixing[employee] = .asking
        let path = "/api/v1/fix/" + employee + "/" + fix.action
        guard let reply = await sideRequest(path) else { return }
        if reply.status == 200, let plan = try? JSONDecoder().decode(FixPlan.self, from: reply.body),
           !plan.confirm.isEmpty, !plan.nonce.isEmpty, !plan.token.isEmpty {
            fixing[employee] = .ready(fix, plan)
        } else {
            await finishFix(problem(reply) ?? "Desk couldn’t check this. Nothing was changed.", for: employee)
        }
    }

    public func cancelFix(for employee: String) {
        if case .ready? = fixing[employee] { fixing[employee] = nil }
    }

    /// The confirmed click, or the same click again when its reply was lost.
    /// The step changes before this returns, so the confirmation can't be pressed twice.
    @discardableResult public func startFix(for employee: String) -> Task<Void, Never>? {
        let fix: Fix, plan: FixPlan, unanswered: Bool
        switch fixing[employee] {
        case .ready(let a, let b)?: (fix, plan, unanswered) = (a, b, false)
        case .unconfirmed(let a, let b)?: (fix, plan, unanswered) = (a, b, true)
        default: return nil
        }
        guard paired, let body = try? JSONEncoder().encode(["nonce": plan.nonce, "token": plan.token,
                                                            "seen": plan.seen]) else { return nil }
        fixing[employee] = .running(fix, plan)
        return Task { await sendFix(fix, plan, body, unanswered: unanswered, for: employee) }
    }

    private func sendFix(_ fix: Fix, _ plan: FixPlan, _ body: Data, unanswered: Bool, for employee: String) async {
        var unanswered = unanswered // an earlier try may have acted
        for _ in 0..<2 {
            guard let reply = await sideRequest("/api/v1/fix/" + employee + "/" + fix.action, post: body) else { return }
            struct Receipt: Decodable { let receipt, text: String }
            if reply.status == 200, let receipt = try? JSONDecoder().decode(Receipt.self, from: reply.body) {
                if receipt.receipt == "done" { statusChanged(for: employee) }
                await finishFix(receipt.text, for: employee)
                return
            }
            if let text = problem(reply) ?? ((400..<500).contains(reply.status)
                ? unanswered ? "Desk can’t tell whether this went through. Check the status in a minute."
                             : "The service refused this. Nothing was changed." : nil) {
                await finishFix(text, for: employee)
                return
            }
            unanswered = true
        }
        fixing[employee] = .unconfirmed(fix, plan)
    }

    private func problem(_ reply: SideReply) -> String? {
        guard reply.status != 200 else { return nil }
        return (try? JSONDecoder().decode(Problem.self, from: reply.body))?.message
    }

    /// Say what happened for a while, and read the new status.
    private func finishFix(_ text: String, for employee: String) async {
        let step = FixStep.said(text)
        fixing[employee] = step
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            if let self, self.fixing[employee] == step { self.fixing[employee] = nil }
        }
        await pollPins()
    }
}
