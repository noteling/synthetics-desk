import Foundation

public struct Question: Decodable {
    public let question_id, body, nonce, token: String

    public enum Validation: Error {
        case invalidLength, requestTooLarge
    }

    public func submission(answer: String) throws -> Data {
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...8192).contains(text.utf8.count) else { throw Validation.invalidLength }
        let data = try JSONEncoder().encode(["answer": text, "nonce": nonce, "token": token])
        guard data.count <= 32768 else { throw Validation.requestTooLarge }
        return data
    }
}

public enum Reply: Equatable {
    case received(String)
    case invalid, pairAgain, forbidden, refresh, approvalRequired, conflict
    case unconfirmed(Data)

    private struct Receipt: Decodable {
        let status, event_id: String
    }

    public init(status: Int?, body: Data, submitted: Data) {
        switch status {
        case 400: self = .invalid
        case 401: self = .pairAgain
        case 403: self = .forbidden
        // Read-only enrollment and a closed question can both return 404 not_open.
        case 404: self = .refresh
        case 409:
            let error = try? JSONDecoder().decode([String: String].self, from: body)
            switch error?["error"] {
            case "approval_required": self = .approvalRequired
            case "conflict": self = .conflict
            case "not_open": self = .refresh
            default: self = .unconfirmed(submitted)
            }
        case 200:
            guard let receipt = try? JSONDecoder().decode(Receipt.self, from: body),
                  receipt.status == "accepted", receipt.event_id.hasPrefix("event-"),
                  receipt.event_id.count > "event-".count,
                  !receipt.event_id.contains(where: { $0.isWhitespace }) else {
                self = .unconfirmed(submitted)
                return
            }
            self = .received(receipt.event_id)
        default:
            self = .unconfirmed(submitted)
        }
    }
}

extension Reply {
    /// For an approval that has no buttons here. The service never runs an unanswered approval.
    public static let approvalElsewhere = "This needs your approval, which Desk can’t give right now. The setup guide says how to turn approvals on. If this employee also messages you in another app, such as Telegram, reply there. Otherwise it won’t be done."

    public var description: String {
        switch self {
        case .received(let id): "Received · \(id). This confirms storage, not action."
        case .invalid: "Invalid answer. Close and reopen the question."
        case .pairAgain: ChatError.expired.description
        case .forbidden: "Authorization failed. Refresh or connect again."
        case .refresh: "Question unavailable. Refresh the inbox."
        case .approvalRequired: Reply.approvalElsewhere
        case .conflict: "A different answer was submitted. Refresh the inbox."
        case .unconfirmed: "Receipt not confirmed. Retry sends the identical answer."
        }
    }
}
