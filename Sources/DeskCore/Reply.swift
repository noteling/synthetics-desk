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
    case invalid, pairAgain, forbidden, refresh, approvalRequired
    case unconfirmed(Data)

    private struct Receipt: Decodable {
        let status, event_id: String
    }

    public init(status: Int?, body: Data, submitted: Data) {
        switch status {
        case 400: self = .invalid
        case 401: self = .pairAgain
        case 403: self = .forbidden
        case 404: self = .refresh
        case 409:
            let error = try? JSONDecoder().decode([String: String].self, from: body)
            self = error?["error"] == "approval_required" ? .approvalRequired : .refresh
        case 200:
            guard let receipt = try? JSONDecoder().decode(Receipt.self, from: body),
                  receipt.status == "accepted", !receipt.event_id.isEmpty else {
                self = .unconfirmed(submitted)
                return
            }
            self = .received(receipt.event_id)
        default:
            self = .unconfirmed(submitted)
        }
    }
}
