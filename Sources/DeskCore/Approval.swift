import Foundation

/// What an employee asks to do, as its card shows it. The ID stands for exactly this request.
public struct ApprovalRequest: Decodable, Equatable {
    let id: String
    public let action: String
    public let answer_by: String
}

/// Whether the person at this Mac is its owner. Touch ID or the Mac password in the app.
public enum OwnerCheck: Equatable, Sendable { case confirmed, cancelled, unavailable }

public enum ApprovalStep: Equatable {
    /// Reading the request again, then Touch ID.
    case checking
    case sending
    /// It was sent and nobody knows whether it arrived. The same decision again can't count twice.
    case unconfirmed
    case failed(String)
}

/// The step and the exact bytes of a decision that was sent.
struct ApprovalState {
    var step: ApprovalStep
    var body: Data?
}

extension Item {
    /// Approve and Decline on the card. The service checks again when it stores the decision.
    public var canApprove: Bool {
        readOnly && approval == true && request.map { !$0.id.isEmpty } == true && validQuestionTarget
            && employee_id.map(valid) == true
    }
}

extension DeskSession {
    public func approvalStep(for pin: QuestionPin) -> ApprovalStep? { approvals[pin.id]?.step }

    public func canDecide(_ pin: QuestionPin) -> Bool {
        guard paired, pin.item?.canApprove == true else { return false }
        // One Touch ID prompt at a time, so it is clear which card it belongs to.
        if approvals.values.contains(where: { $0.step == .checking }) { return false }
        switch approvals[pin.id]?.step {
        case nil, .failed: return true
        case .checking, .sending, .unconfirmed: return false
        }
    }

    /// Approve or decline what the card shows. Nothing is sent before the owner confirmed an approval.
    public func decide(_ pin: QuestionPin, approve: Bool) async {
        guard canDecide(pin), let shown = pin.item?.request else { return }
        struct Plan: Decodable { let request, prompt, nonce, token: String }
        let session = pairing
        approvals[pin.id] = ApprovalState(step: .checking)
        guard let reply = await sideRequest(path(pin)) else { return }
        if let reason = refusal(reply) { await settle(pin, reason, closed: false); return }
        guard reply.status == 200, let plan = try? JSONDecoder().decode(Plan.self, from: reply.body),
              !plan.prompt.isEmpty, !plan.nonce.isEmpty, !plan.token.isEmpty else {
            let refused = (400..<500).contains(reply.status)
            approvals[pin.id]?.step = .failed(refused ? "Nothing was sent. The service refused this."
                                                      : "Nothing was sent. Desk couldn’t reach the service on this Mac.")
            return
        }
        guard plan.request == shown.id else {
            await settle(pin, "This request has changed since you looked at it, so nothing was approved.", closed: false)
            return
        }
        if approve {
            let answer = await ownerCheck(plan.prompt)
            guard pairing == session, paired else { return }
            switch answer {
            case .confirmed: break
            case .cancelled: approvals[pin.id] = nil; return
            case .unavailable:
                approvals[pin.id]?.step = .failed("Nothing was approved. This Mac can’t ask for Touch ID or your password right now.")
                return
            }
        }
        guard let body = try? JSONEncoder().encode(["nonce": plan.nonce, "token": plan.token, "request": plan.request,
                                                    "decision": approve ? "approve" : "decline"]) else { return }
        approvals[pin.id] = ApprovalState(step: .sending, body: body)
        await send(body, for: pin, sentBefore: false)
    }

    /// The same decision once more. It was confirmed before it was first sent, and can't count twice.
    public func retryDecision(_ pin: QuestionPin) async {
        guard paired, approvals[pin.id]?.step == .unconfirmed, let body = approvals[pin.id]?.body else { return }
        approvals[pin.id]?.step = .sending
        await send(body, for: pin, sentBefore: true)
    }

    private func path(_ pin: QuestionPin) -> String { "/api/v1/approval/" + pin.employee + "/" + pin.id.question }

    private func send(_ body: Data, for pin: QuestionPin, sentBefore: Bool) async {
        struct Receipt: Decodable { let receipt, text: String }
        var maybeSaved = sentBefore
        for _ in 0..<2 {
            guard let reply = await sideRequest(path(pin), post: body) else { return }
            if reply.status == 200, let receipt = try? JSONDecoder().decode(Receipt.self, from: reply.body),
               ["approved", "declined"].contains(receipt.receipt) {
                await settle(pin, receipt.text, closed: true, good: receipt.receipt == "approved")
                return
            }
            if let reason = refusal(reply) { await settle(pin, reason, closed: false); return }
            if (400..<500).contains(reply.status) {
                if maybeSaved { break } // says nothing about the first try
                approvals[pin.id]?.step = .failed("Nothing was sent. The service refused this.")
                return
            }
            maybeSaved = true
        }
        approvals[pin.id]?.step = .unconfirmed
    }

    /// The service's own reason why this request can't be decided any more.
    private func refusal(_ reply: SideReply) -> String? {
        struct Problem: Decodable { let error, message: String }
        guard reply.status == 409, let problem = try? JSONDecoder().decode(Problem.self, from: reply.body),
              problem.error == "changed" else { return nil }
        return problem.message
    }

    /// Say how it ended above the cards, and read them again: this one is gone or shows something else now.
    private func settle(_ pin: QuestionPin, _ text: String, closed: Bool, good: Bool = false) async {
        approvals[pin.id] = nil
        if closed { pinBoard.accept(pin.id) }
        show(CardNotice(sent: good, words: text), for: pin.employee, .seconds(10))
        await pollPins()
    }
}
