import Foundation

public struct ChatSubmission: Identifiable {
    public enum State: Equatable {
        case held, pending, notSent, rejected(Int), unconfirmed
        case accepted(thread: String, id: String)
    }

    public let id = UUID()
    let uploadID = UUID()
    public let employee: String
    public internal(set) var thread: String?
    public let text: String
    public internal(set) var file: DraftFile? = nil
    public internal(set) var uploadRefusal: String?
    var handle: String?
    public internal(set) var state: State = .pending

    public static func allowed(_ text: String, file: DraftFile? = nil) -> Bool {
        text.utf8.count <= 8192 && !text.utf8.contains(0) &&
            (file != nil || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    func payload(auth: Data) throws -> Data {
        struct Auth: Decodable { let nonce, token: String }
        let credentials = try JSONDecoder().decode(Auth.self, from: auth)
        guard !credentials.nonce.isEmpty, !credentials.token.isEmpty else { throw ChatError.invalid }
        var body: [String: Any] = [
            "nonce": credentials.nonce, "token": credentials.token,
            "thread": (thread as Any?) ?? NSNull(), "text": text, "request_id": id.uuidString
        ]
        if file != nil {
            guard let handle else { throw ChatError.invalid }
            body["attachment_handle"] = handle
        }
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

// Presentation only. Never retain upload bytes, handles or retry authority here.
public struct LocalBubble: Identifiable {
    public let id: UUID
    public let text: String
    public let filename: String?
    public let status: String
    let employee: String
    let acceptedID: String?

    init(_ item: ChatSubmission, acceptedID: String? = nil, queued: Bool = false) {
        id = item.id
        text = item.text
        filename = item.file?.name
        employee = item.employee
        self.acceptedID = acceptedID
        status = acceptedID != nil ? "Stored · waiting for history" : queued ? "Queued" : "Sending…"
    }
}
