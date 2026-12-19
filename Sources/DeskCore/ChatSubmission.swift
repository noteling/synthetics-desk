import Foundation

public struct ChatSubmission: Identifiable {
    public enum State: Equatable {
        case held, pending, notSent, rejected(Int), unconfirmed
        case accepted(thread: String, id: String)
    }

    public let id = UUID()
    public let employee: String
    public let thread: String?
    public let text: String
    public internal(set) var state: State = .pending

    public static func allowed(_ text: String) -> Bool {
        text.utf8.count <= 8192 && !text.utf8.contains(0) &&
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func payload(auth: Data) throws -> Data {
        struct Auth: Decodable { let nonce, token: String }
        let credentials = try JSONDecoder().decode(Auth.self, from: auth)
        guard !credentials.nonce.isEmpty, !credentials.token.isEmpty else { throw ChatError.invalid }
        let body: [String: Any] = [
            "nonce": credentials.nonce, "token": credentials.token,
            "thread": (thread as Any?) ?? NSNull(), "text": text, "request_id": id.uuidString
        ]
        return try JSONSerialization.data(withJSONObject: body)
    }

    func receipt(_ data: Data) -> State {
        struct Response: Decodable { let receipt, thread, id: String }
        guard let row = try? JSONDecoder().decode(Response.self, from: data),
              row.receipt == "accepted", valid(row.id), valid(row.thread),
              thread == nil || thread == row.thread else { return .unconfirmed }
        return .accepted(thread: row.thread, id: row.id)
    }
}
