import Foundation

public struct ChatSubmission: Identifiable {
    public enum State: Equatable {
        case held, pending, notSent, rejected(Int), unconfirmed
        case accepted(thread: String, id: String)
    }

    public let id = UUID()
    let uploadID = UUID()
    public let written = Date()
    public let employee: String
    public internal(set) var thread: String?
    public let text: String
    public internal(set) var file: DraftFile? = nil
    public internal(set) var uploadRefusal: String?
    var handle: String?
    public internal(set) var state: State = .pending

    /// Trying again sends the same message, which the service recognises. A refused one needs a change first.
    public var canRetry: Bool { [.unconfirmed, .notSent, .held].contains(state) }

    /// What went wrong, in his words. Nil while nothing has.
    public var problem: String? {
        switch state {
        case .pending, .accepted: nil
        case .held: "Not sent yet. It was waiting for the message above."
        case .notSent: "Not sent. Desk couldn’t reach the service on this Mac."
        case .unconfirmed: "Not sure this arrived. Trying again can’t send it twice."
        case .rejected(403): "Not sent. Writing to this person is turned off."
        case .rejected(404): "Not sent. Desk can’t find this person any more."
        case .rejected(507): "Not sent. There’s no room left for attachments in this chat."
        case .rejected: "Not sent. " + (uploadRefusal ?? "The service refused this message.")
        }
    }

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
    public enum Status { case sending, sent, waiting, stopped }
    public let id: UUID
    public let text: String
    public let filename: String?
    public let written: Date
    public let status: Status
    let employee: String
    let acceptedID: String?

    init(_ item: ChatSubmission, _ status: Status, acceptedID: String? = nil) {
        id = item.id
        text = item.text
        filename = item.file?.name
        written = item.written
        employee = item.employee
        self.status = status
        self.acceptedID = acceptedID
    }

    public var label: String? {
        switch status {
        case .sending: "Sending…"
        case .sent: "Sent"
        case .waiting: "Waiting for the message above"
        case .stopped: nil // The problem and what he can do about it are shown instead.
        }
    }
}
