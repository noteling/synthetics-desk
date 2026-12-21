import Foundation
import Observation

final class DeskTransport: NSObject, URLSessionTaskDelegate {
    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        return config
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let session = URLSession(configuration: configuration(), delegate: DeskTransport(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (body, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (body, http)
    }
}

@MainActor @Observable public final class DeskSession {
    private var port: UInt16 = 8766
    private var origin: String { "http://127.0.0.1:\(port)" }

    private var didPair = false
    private var pairingTitle: String {
        didPair ? "Connect to your local desk" : "Pair once more to see all your employees"
    }

    public var placeholder: String? {
        guard paired else { return busy ? "Connecting…" : pairingTitle }
        guard let inbox else { return busy ? "Loading inbox…" : "Inbox unavailable" }
        return message == nil && inbox.teamRows == nil && inbox.needs_you.isEmpty && inbox.worth_noticing.isEmpty &&
            inbox.blockers.isEmpty && inbox.you_could.isEmpty ? "You’re all caught up" : nil
    }
    public private(set) var outgoing: ChatSubmission?
    private var cookie: String?
    public var paired: Bool { cookie != nil }
    public private(set) var busy = false {
        didSet {
            if busy { readID = nil; pinReadID = nil }
            else if sideRequestExpired { expireAfterSideRequest() }
        }
    }
    private var batchTarget: Destination?
    private var queued = [(text: String, file: DraftFile?)]()
    private var files = [Destination: DraftFile]()
    public var queuedCount: Int { queued.count }
    private var drafts = [Destination: String]()
    @ObservationIgnored private var pulse = TypingPulse()
    @ObservationIgnored private var idle: Task<Void, Never>?
    @ObservationIgnored private var signal: Task<Void, Never>?
    private var burst = UUID()
    private var sideRequestExpired = false
    public private(set) var pairing = UUID()
    public private(set) var panel = GroupPanel()
    private var groupReadID: UUID?
    public private(set) var groupWrite: GroupWrite? {
        didSet {
            // Covers immediate receipts, retries and later snapshot reconciliation alike.
            guard let write = groupWrite, case .accepted = write.state else { return }
            let route = write.groupID.map(GroupRoute.thread) ?? .create
            let submitted = GroupDraft(text: write.content, people: Set(write.employees))
            if panel.drafts[route] == submitted { panel.drafts[route] = nil }
        }
    }
    private var dots = ReplyDots()
    public var unread: Set<String> { dots.unread }

    public func viewed(_ reply: String, at target: Destination, active: Bool, visible: Bool) {
        guard target == destination, chatError == nil,
              chat?.timeline.contains(where: { $0.id == reply && $0.direction == .employee }) == true
        else { return }
        dots.viewed(target.employee, reply: reply, active: active, visible: visible)
    }
    private struct DisplayKey: Hashable {
        let target: Destination
        let id: String
    }
    @ObservationIgnored private var displaying = Set<DisplayKey>()
    @ObservationIgnored private var delivered = Set<DisplayKey>()

    // The visibility event is the evidence. Polling must never generate a receipt.
    public func display(_ id: String, at target: Destination, active: Bool, visible: Bool) async {
        let key = DisplayKey(target: target, id: id)
        func eligible() -> Bool {
            target == destination && chatError == nil && !sideRequestExpired &&
                chat?.timeline.contains { $0.id == id && $0.requiresDisplay } == true
        }
        guard active, visible, valid(target.employee), eligible(),
              !delivered.contains(key), displaying.insert(key).inserted else { return }
        defer { displaying.remove(key) }

        var request = URLRequest(url: URL(string: origin + "/api/v1/chat/" + target.employee + "/display")!)
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        struct Auth: Decodable { let nonce, token: String }
        guard let bytes = await displayResponse(request, target), eligible(),
              let auth = try? JSONDecoder().decode(Auth.self, from: bytes),
              !auth.nonce.isEmpty, !auth.token.isEmpty else { return }
        request.httpMethod = "POST"
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(["nonce": auth.nonce, "token": auth.token, "id": id])
        struct Receipt: Decodable { let id, receipt: String }
        guard let data = await displayResponse(request, target),
              let result = try? JSONDecoder().decode(Receipt.self, from: data),
              result.id == id, result.receipt == "delivered" else { return }
        delivered.insert(key)
    }

    private func displayResponse(_ request: URLRequest, _ target: Destination) async -> Data? {
        guard let (body, response) = try? await send(request), pairing == target.pairing,
              response.url == request.url else { return nil }
        switch response.statusCode {
        case 200: return body
        case 401: expireAfterSideRequest()
        case 404 where destination == target: await chatRead(.poll)
        default: break
        }
        return nil
    }

    private var readID: UUID?
    public private(set) var chat: Conversations?
    public private(set) var chatError: ChatError?
    private var pinBoard = PinBoard()
    public func pins(for employee: String) -> [QuestionPin] {
        pinBoard.rows.filter { $0.employee == employee }
    }

    public private(set) var inbox: Inbox? {
        didSet { pinBoard.update(inbox) }
    }
    public private(set) var message: String?

    typealias Send = @MainActor (URLRequest) async throws -> (Data, HTTPURLResponse)
    private let send: Send

    public convenience init() {
        self.init { try await DeskTransport.send($0) }
    }

    init(send: @escaping Send) {
        self.send = send
    }

    public func openChat(_ code: String, port: String) async {
        guard !busy, !paired else { return }
        await connect(code, port: port)
        await chatRead(.start)
    }

    public func pair(_ code: String, port: String = "8766") async {
        guard !busy, !paired else { return }
        await connect(code, port: port)
        await refresh()
    }

    private func connect(_ code: String, port input: String) async {
        guard !busy, !paired, !code.isEmpty else { return }
        guard input.utf8.allSatisfy({ (48...57).contains($0) }),
              let number = UInt16(input), number > 0 else {
            message = "Enter a port from 1 to 65535."
            return
        }
        port = number
        busy = true
        defer { busy = false }
        message = nil
        var request = URLRequest(url: URL(string: origin + "/pair")!)
        request.httpMethod = "POST"
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let escaped = code.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        request.httpBody = Data("code=\(escaped)".utf8)
        guard let (_, response) = try? await send(request) else {
            message = "Start Answer Desk on this Mac or correct port \(port), then pair again."
            return
        }
        guard response.url == request.url, response.statusCode == 303,
              let header = response.value(forHTTPHeaderField: "Set-Cookie"),
              let value = header.split(separator: ";").first,
              value.hasPrefix("desk="), value.count == 69,
              value.dropFirst(5).allSatisfy({ $0.isHexDigit && $0.isASCII }) else {
            message = "Check the Answer Desk port and pair with a fresh one-time code."
            return
        }
        cookie = String(value)
        didPair = true
    }

    public func refresh() async {
        guard !busy, paired, editor == nil else { return }
        busy = true
        defer { busy = false }
        await loadInbox()
    }

    private var pinReadID: UUID?
    public private(set) var pinsUnavailable = false

    // A background inbox read neither takes the composer lock nor displaces
    // chat history. Exclusive requests invalidate it before suspension.
    public func pollPins() async {
        guard paired, !busy, editor == nil, pinReadID == nil else { return }
        let id = UUID()
        pinReadID = id
        defer { if pinReadID == id { pinReadID = nil } }
        await loadInbox(poll: id)
    }

    private func loadInbox(poll: UUID? = nil) async {
        var request = URLRequest(url: URL(string: origin + "/api/v1/inbox")!)
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        do {
            let (data, response) = try await send(request)
            guard poll == pinReadID else { return }
            guard response.url == request.url else { throw URLError(.badServerResponse) }
            if response.statusCode == 401 {
                clear()
                message = ChatError.expired.description
                return
            }
            // Preserve the last snapshot on a transient outage, not denied
            // reads or an invalid replacement.
            if (400..<500).contains(response.statusCode) { inbox = nil }
            guard response.statusCode == 200 else { throw URLError(.badServerResponse) }
            inbox = nil
            inbox = try JSONDecoder().decode(Inbox.self, from: data).validated()
            pinsUnavailable = false
            if poll == nil { message = nil }
        } catch {
            guard poll == pinReadID else { return }
            pinsUnavailable = true
            if poll != nil { return }
            message = "Check that Answer Desk is running on port \(port), then choose Refresh."
        }
    }

    public struct Editor: Identifiable {
        public let id = UUID()
        public let itemID: String
        public let question: Question
        fileprivate let key: QuestionPin.ID
        fileprivate let url: URL
    }

    public private(set) var editor: Editor?
    public private(set) var result: Reply?

    public private(set) var approvalURL: URL?
    public struct Recovery {
        public let home, answer: String
    }
    public private(set) var recovery: Recovery?
    public func dismissRecovery() { recovery = nil }

    public func openPin(_ item: Item) async {
        guard let employee = chat?.employee,
              pins(for: employee.id).contains(where: { $0.item == item }) else { return }
        await open(item)
    }

    public func open(_ item: Item) async {
        guard paired, !busy, editor == nil, recovery == nil, item.canAnswer,
              let url = URL(string: origin + "/api/v1/q/\(item.home)/\(item.ref.id)") else { return }
        guard inbox?.containsUniqueTarget(item) == true else {
            message = "Question changed or ambiguous. Try Refresh."
            return
        }
        busy = true
        defer { busy = false }
        var request = URLRequest(url: url)
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        approvalURL = nil
        message = nil
        defer {
            if editor == nil && message == nil { message = "Couldn’t open this question. Try Refresh." }
        }
        guard let (data, response) = try? await send(request), response.url == url else { return }
        guard response.statusCode == 200 else {
            let failure = Reply(status: response.statusCode, body: data, submitted: Data())
            if case .unconfirmed = failure { return }
            if failure == .refresh {
                await refreshAfterClosure()
                return
            }
            if failure == .pairAgain { clear() }
            if failure == .approvalRequired {
                approvalURL = URL(string: origin + "/q/\(item.home)/\(item.ref.id)")
            }
            message = failure.description
            return
        }
        guard let question = try? JSONDecoder().decode(Question.self, from: data),
              question.question_id == item.ref.id,
              [question.body, question.nonce, question.token].allSatisfy({
                  !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              }) else { return }
        message = nil
        editor = Editor(itemID: item.id, question: question, key: .init(item), url: url)
    }

    public func close() {
        guard !busy else { return }
        editor = nil
        result = nil
    }

    public func answer(_ target: Editor, _ text: String) async {
        guard !busy, editor?.id == target.id, result == nil,
              let bytes = try? target.question.submission(answer: text) else { return }
        await post(target, bytes)
    }

    public func retry(_ target: Editor) async {
        guard !busy, editor?.id == target.id, case .unconfirmed(let bytes) = result else { return }
        await post(target, bytes)
    }

    private func post(_ target: Editor, _ bytes: Data) async {
        busy = true
        defer { busy = false }
        var request = URLRequest(url: target.url)
        request.httpMethod = "POST"
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = bytes
        guard let (data, response) = try? await send(request), response.url == target.url else {
            result = .unconfirmed(bytes)
            return
        }
        let reply = Reply(status: response.statusCode, body: data, submitted: bytes)
        if case .received = reply { pinBoard.accept(target.key) }
        if response.statusCode == 409 {
            // Never replay a refused answer against a refreshed nonce.
            if let payload = try? JSONDecoder().decode([String:String].self, from: bytes),
               let answer = payload["answer"] {
                recovery = Recovery(home: target.key.home, answer: answer)
            }
            await refreshAfterClosure()
            if paired && reply != .refresh {
                message = reply == .conflict ? reply.description : "Answer refused. Check the inbox."
            }
        } else if reply == .refresh {
            await refreshAfterClosure()
        } else if reply == .pairAgain {
            clear()
            message = reply.description
        } else {
            result = reply
        }
    }

    // Called while busy: no other editor can open during the reload.
    private func refreshAfterClosure() async {
        editor = nil
        result = nil
        inbox = nil
        await loadInbox()
        if paired {
            message = message.map { "Question no longer open; refresh failed. " + $0 }
                ?? "Question no longer open. Inbox refreshed."
        }
    }

    // Navigation can displace a poll, never vice versa. Exclusive operations
    // invalidate reads before suspension, including inbox and answer requests.
    public func chatRead(_ action: ChatRead) async {
        guard !busy, editor == nil else { return }
        await readChat(action)
    }

    private func readChat(_ action: ChatRead) async {
        guard paired, action == .start || chat != nil else { return }
        if action == .poll && readID != nil { return }
        let id = UUID()
        readID = id
        defer { if readID == id { readID = nil } }
        do {
            let updated = try await Conversations.load(action, from: chat) { path in
                guard self.readID == id else { throw CancellationError() }
                var request = URLRequest(url: URL(string: self.origin + path)!)
                request.setValue(self.cookie, forHTTPHeaderField: "Cookie")
                let (data, response) = try await self.send(request)
                guard self.readID == id else { throw CancellationError() }
                guard response.url == request.url else { throw ChatError.invalid }
                guard response.statusCode == 200 else { throw ChatError(status: response.statusCode) }
                return data
            }
            guard readID == id else { return }
            if updated.employee?.id != destination?.employee { stopTyping() }
            if case .employee = action { showGroup(nil) }
            chat = updated
            dots.refresh(updated.employees.rows)
            if let outgoing, let employee = updated.employee,
               updated.timeline.contains(where: { outgoing.matches($0, employee: employee.id) }) {
                holdNext(after: outgoing, thread: outgoing.thread)
            }
            chatError = nil
        } catch {
            guard readID == id else { return }
            let failure = error as? ChatError ?? .unavailable
            if failure == .expired {
                clear()
                message = failure.description
            } else {
                stopTyping()
                if action != .poll || failure != .unavailable { chat = nil; dots = ReplyDots() }
                chatError = failure
            }
        }
    }

    public func disconnect() {
        guard !busy else { return }
        clear()
    }

    private func clear() {
        delivered.removeAll()
        displaying.removeAll()
        idle?.cancel()
        signal?.cancel()
        signal = nil
        pulse = TypingPulse()
        sideRequestExpired = false
        recovery = nil
        approvalURL = nil
        pinReadID = nil
        pinsUnavailable = false
        pinBoard = PinBoard()
        groupWrite = nil
        panel = GroupPanel()
        groupReadID = nil
        pairing = UUID()
        dots = ReplyDots()
        files.removeAll()
        drafts.removeAll()
        queued.removeAll()
        batchTarget = nil
        outgoing = nil
        editor = nil
        result = nil
        cookie = nil
        inbox = nil
        message = nil
        readID = nil
        chat = nil
        chatError = nil
    }
}

extension DeskSession {
    public func sendChat(employee: String, thread: String?, text: String) async {
        guard paired, !busy, editor == nil, outgoing == nil,
              valid(employee), thread.map(valid) ?? true,
              ChatSubmission.allowed(text) else { return }
        await drain(ChatSubmission(employee: employee, thread: thread, text: text))
    }

    public func dismissChat(_ id: UUID) {
        guard !busy, let outgoing, outgoing.id == id else { return }
        holdNext(after: outgoing, thread: outgoing.thread)
    }

    // A dismissal or a late history echo isn't consent to resume a stopped batch.
    private func holdNext(after sent: ChatSubmission, thread: String?) {
        outgoing = nil
        guard !queued.isEmpty else { return }
        outgoing = dequeue(employee: sent.employee, thread: thread)
        outgoing?.state = .held
    }

    private func dequeue(employee: String, thread: String?) -> ChatSubmission {
        let item = queued.removeFirst()
        return ChatSubmission(employee: employee, thread: thread, text: item.text, file: item.file)
    }

    public func retryChat() async {
        guard let outgoing, outgoing.state == .unconfirmed else { return }
        await retrySubmission(outgoing.id)
    }

    private func stage(_ file: DraftFile, for submission: ChatSubmission) async throws -> String? {
        let path = origin + "/api/v1/chat/" + submission.employee + "/attachments"
        var request = URLRequest(url: URL(string: path)!)
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        for method in ["GET", "POST"] {
            let (data, response) = try await send(request)
            guard response.url == request.url else { throw ChatError.invalid }
            guard response.statusCode == 200 else {
                chatFailure(response.statusCode, posted: false, retry: false)
                if method == "POST" {
                    outgoing?.uploadRefusal = DraftFile.uploadRefusal(status: response.statusCode, body: data)
                }
                return nil
            }
            if method == "POST" { return try file.verifiedHandle(data) }
            request = try file.upload(request, auth: data, origin: origin, id: submission.uploadID)
        }
        throw ChatError.invalid
    }

    private func transmit(_ submission: ChatSubmission, retry: Bool) async {
        outgoing = submission
        outgoing?.state = .pending
        var request = URLRequest(url: URL(string: origin + "/api/v1/chat/" + submission.employee + "/send")!)
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        var posted = false
        do {
            var submission = submission
            if let file = submission.file, submission.handle == nil {
                guard let handle = try await stage(file, for: submission) else { return }
                submission.handle = handle
                outgoing?.handle = handle
            }
            let (data, response) = try await send(request)
            guard response.url == request.url else { throw ChatError.invalid }
            guard response.statusCode == 200 else {
                chatFailure(response.statusCode, posted: false, retry: retry)
                return
            }
            request.httpBody = try submission.payload(auth: data)
            request.httpMethod = "POST"
            request.setValue(origin, forHTTPHeaderField: "Origin")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            posted = true
            let (body, result) = try await send(request)
            guard result.url == request.url else { throw ChatError.invalid }
            guard result.statusCode == 200 else {
                chatFailure(result.statusCode, posted: true, retry: retry)
                return
            }
            outgoing?.state = submission.receipt(body)
        } catch {
            outgoing?.state = posted || retry ? .unconfirmed : .notSent
        }
    }

    private func chatFailure(_ status: Int, posted: Bool, retry: Bool) {
        if status == 401 {
            clear()
            message = ChatError.expired.description
        } else if [400,403,404,409,413,415,507].contains(status) && !retry {
            outgoing?.state = .rejected(status)
        } else {
            outgoing?.state = posted || retry ? .unconfirmed : .notSent
        }
    }
}

extension ChatSubmission {
    func matches(_ row: ChatMessage, employee: String) -> Bool {
        guard self.employee == employee, row.direction == .human else { return false }
        switch state {
        case .accepted(_, let message):
            return message == row.id
        case .unconfirmed:
            return row.request_id == id
        default: return false
        }
    }
}

extension DeskSession {
    public struct Destination: Hashable {
        fileprivate let pairing: UUID
        fileprivate let employee: String
    }

    public var destination: Destination? {
        guard panel.route == nil, let employee = chat?.employee else { return nil }
        return Destination(pairing: pairing, employee: employee.id)
    }

    public func edit(_ text: String, at target: Destination) {
        guard target == destination else { return }
        guard !text.utf8.elementsEqual(draft(at: target).utf8) else { return }
        drafts[target] = text.isEmpty ? nil : text
        guard !text.isEmpty, chatError == nil else { stopTyping(); return }
        if pulse.edit(at: .now) { enqueueTyping(true, target) }
        idle?.cancel()
        idle = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard !Task.isCancelled, let self, self.destination == target,
                  self.pulse.stopIfIdle(at: .now) else { return }
            self.enqueueTyping(false, target)
        }
    }

    public func draft(at target: Destination) -> String { drafts[target] ?? "" }

    public func attach(_ file: DraftFile?, at target: Destination) {
        guard target == destination else { return }
        files[target] = file
    }

    public func file(at target: Destination) -> DraftFile? { files[target] }

    public var canCompose: Bool {
        guard paired, editor == nil else { return false }
        if busy {
            return batchTarget != nil && destination == batchTarget &&
                (outgoing == nil || outgoing?.state == .pending)
        }
        return outgoing == nil
    }

    public func compose(_ target: Destination) async {
        let text = draft(at: target), file = files[target]
        guard target == destination, canCompose, valid(target.employee),
              ChatSubmission.allowed(text, file: file) else { return }
        files[target] = nil
        stopTyping()
        drafts[target] = nil
        if busy {
            queued.append((text, file))
            return
        }
        await drain(ChatSubmission(employee: target.employee, thread: nil, text: text, file: file))
    }

    public func retrySubmission(_ id: UUID) async {
        guard paired, !busy, editor == nil, let outgoing, outgoing.id == id,
              outgoing.state == .unconfirmed || outgoing.state == .held ||
                (outgoing.state == .notSent && outgoing.file != nil) else { return }
        await drain(outgoing)
    }

    // Only one batch owns the wire. Queued followers inherit
    // the accepted thread, never another null thread or a later selection.
    private func drain(_ first: ChatSubmission) async {
        busy = true
        defer { batchTarget = nil; busy = false }
        if let target = destination, target.employee == first.employee {
            batchTarget = target
        }
        var next = first
        while true {
            await transmit(next, retry: next.state == .unconfirmed)
            guard case .accepted(let thread, _) = outgoing?.state else {
                if paired { await readChat(.poll) }
                return
            }
            outgoing = nil
            if queued.isEmpty { await readChat(.poll) }
            guard paired, !queued.isEmpty else { return }
            next = dequeue(employee: first.employee, thread: thread)
        }
    }
}

extension DeskSession {
    private func stopTyping() {
        idle?.cancel()
        if pulse.stop(), let target = destination { enqueueTyping(false, target) }
    }

    // Serialize hints separately from submissions. Never replay old activity
    // after a slow connection, a switch or a new pairing.
    private func enqueueTyping(_ active: Bool, _ target: Destination) {
        if !active { burst = UUID() }
        let deadline = ContinuousClock.now + .seconds(3)
        signal = Task { [weak self, burst, previous = signal] in
            await previous?.value
            guard let self, self.pairing == target.pairing, valid(target.employee),
                  !self.sideRequestExpired, ContinuousClock.now < deadline,
                  !active || (self.destination == target && self.burst == burst) else { return }
            var request = URLRequest(url: URL(string: self.origin + "/api/v1/chat/employees/" +
                                             target.employee + "/typing")!)
            request.timeoutInterval = 2
            request.setValue(self.cookie, forHTTPHeaderField: "Cookie")
            struct Auth: Decodable { let nonce, token: String }
            guard let data = await self.typingResponse(request, target, expecting: 200),
                  ContinuousClock.now < deadline, !active || (self.destination == target && self.burst == burst),
                  let auth = try? JSONDecoder().decode(Auth.self, from: data),
                  [auth.nonce, auth.token].allSatisfy({
                      !$0.isEmpty && $0.utf8.allSatisfy { (33...126).contains($0) }
                  }) else { return }
            request.httpMethod = "POST"
            request.setValue(self.origin, forHTTPHeaderField: "Origin")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(auth.nonce, forHTTPHeaderField: "X-Desk-Nonce")
            request.setValue(auth.token, forHTTPHeaderField: "X-Desk-Token")
            request.httpBody = Data("{\"typing\":\(active)}".utf8)
            _ = await self.typingResponse(request, target, expecting: 204)
        }
    }

    private func typingResponse(_ request: URLRequest, _ target: Destination, expecting: Int) async -> Data? {
        guard let (body, response) = try? await send(request), pairing == target.pairing,
              response.url == request.url else { return nil }
        if response.statusCode == 401 { expireAfterSideRequest() }
        return response.statusCode == expecting ? body : nil
    }

    private func expireAfterSideRequest() {
        // Let an in-flight submission finish handling its receipt first.
        guard !busy else { sideRequestExpired = true; return }
        clear()
        message = ChatError.expired.description
    }
}

extension DeskSession {
    public func currentFile(_ row: ChatMessage, at target: Destination) -> Bool {
        !Task.isCancelled && !sideRequestExpired && target == destination && chatError == nil &&
            row.media != nil && chat?.history?.rows.contains(row) == true
    }

    public func removeFile(_ row: ChatMessage, at target: Destination) async -> Bool {
        guard !busy, editor == nil, row.direction == .human,
              row.kind == .message || row.kind == .attachment,
              let media = row.media, valid(target.employee), currentFile(row, at: target) else { return false }
        busy = true // invalidate older reads before taking ownership of the wire
        defer { busy = false }
        var request = URLRequest(url: URL(string: origin + "/api/v1/chat/" + target.employee + "/remove")!)
        request.setValue(cookie, forHTTPHeaderField: "Cookie")

        func response(_ request: URLRequest) async -> Data? {
            guard let (data, reply) = try? await send(request), reply.url == request.url else { return nil }
            if reply.statusCode == 401 { expireAfterSideRequest() }
            return reply.statusCode == 200 ? data : nil
        }
        struct Auth: Decodable { let nonce, token: String }
        struct Receipt: Decodable { let receipt: String }
        guard let data = await response(request),
              let auth = try? JSONDecoder().decode(Auth.self, from: data),
              !auth.nonce.isEmpty, !auth.token.isEmpty,
              let body = try? JSONEncoder().encode(["nonce": auth.nonce, "token": auth.token,
                                                    "handle": media.handle]),
              currentFile(row, at: target) else { return false }
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let result = await response(request),
              let receipt = try? JSONDecoder().decode(Receipt.self, from: result),
              receipt.receipt == "removed" else { return false }

        // Poll can fail or stop before this page. Drop even an older preview now.
        chat?.markRemoved(row)
        await readChat(.poll)
        return true
    }

    public func download(_ row: ChatMessage, at target: Destination) async -> DraftFile? {
        func current() -> Bool {
            currentFile(row, at: target)
        }
        guard current(), valid(target.employee), let media = row.media,
              row.kind == .message || row.kind == .attachment else { return nil }
        let path = "/api/v1/chat/" + target.employee + "/attachments/" + media.handle
        var request = URLRequest(url: URL(string: origin + path)!)
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        guard let (bytes, response) = try? await send(request),
              response.url == request.url, pairing == target.pairing else { return nil }
        if response.statusCode == 401 { expireAfterSideRequest() }
        guard response.statusCode == 200, response.mimeType == media.mime,
              bytes.count == media.size, current() else { return nil }
        let verified = await Task.detached { () -> DraftFile? in
            guard let file = try? DraftFile(name: media.name, bytes: bytes),
                  media.matches(file) else { return nil }
            return file
        }.value
        return current() ? verified : nil
    }
}

extension DeskSession {
    public func readGroups() async throws -> [DeskGroup] {
        let scope = pairing
        let rows: [GroupRecord] = try await groupSnapshot("/api/v1/chat/groups", scope)
        let groups = try rows.map { try DeskGroup($0, pairing: scope) }
        reconcile(groups: groups)
        return groups
    }

    public func readTimeline(_ group: DeskGroup) async throws -> [GroupMessage] {
        let rows: [GroupMessage] = try await groupSnapshot("/api/v1/chat/groups/\(group.id)/timeline", group.pairing)
        let members = Set(group.members)
        guard rows.allSatisfy({ $0.matches(members) }),
              zip(rows, rows.dropFirst()).allSatisfy({ $0.seq > $1.seq }) else { throw ChatError.invalid }
        reconcile(group: group, rows: rows)
        return rows
    }

    // Status can change without a new message. Replace the entire snapshot
    // atomically, restarting at most once on concurrent changes or cursor loss.
    private func groupSnapshot<Row>(_ path: String, _ scope: UUID) async throws -> [Row]
        where Row: Identifiable & Decodable, Row.ID == String {
        func read(_ endpoint: String) async throws -> Data {
            guard paired, !sideRequestExpired, pairing == scope, !Task.isCancelled else { throw CancellationError() }
            var request = URLRequest(url: URL(string: origin + endpoint)!)
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
            let (data, response) = try await send(request)
            guard pairing == scope, !sideRequestExpired else { throw CancellationError() }
            guard response.url == request.url else { throw ChatError.invalid }
            if response.statusCode == 401 { expireAfterSideRequest() }
            try Task.checkCancellation()
            if response.statusCode == 404 && endpoint != path { throw ChatError.restart }
            guard response.statusCode == 200 else { throw ChatError(status: response.statusCode) }
            return data
        }
        for attempt in 0...1 {
            do {
                let data = try await read(path)
                var page = try ChatPage<Row>(path: path) { _ in data }
                while let cursor = page.older {
                    let next = try await read(path + "?older=" + cursor)
                    try page.more { _ in next }
                }
                return page.rows
            } catch ChatError.restart where attempt == 0 { continue }
        }
        throw ChatError.restart
    }
}

extension DeskSession {
    public func submitDraft(_ draft: GroupDraft, at route: GroupRoute, pairing scope: UUID) async {
        guard scope == pairing, panel.enabled, panel.route == route, draft == panel.draft else { return }
        let ids = draft.people.sorted()
        switch route {
        case .create:
            await createGroup(draft.text, members: ids, pairing: scope)
        case .thread:
            guard let group = panel.selected else { return }
            await sendGroup(group, text: draft.text, mentions: ids)
        }
    }

    public func createGroup(_ name: String, members: [String], pairing scope: UUID) async {
        guard scope == pairing, name.utf8.count <= 80, ChatSubmission.allowed(name),
              members.count >= 2, Set(members).count == members.count,
              members.allSatisfy(valid), !members.contains("human") else { return }
        await submitGroup(GroupWrite(groupID: nil, content: name, employees: members))
    }

    public func sendGroup(_ group: DeskGroup, text: String, mentions: [String]) async {
        guard group.pairing == pairing, ChatSubmission.allowed(text),
              Set(mentions).count == mentions.count, Set(group.members).isSuperset(of: mentions) else { return }
        await submitGroup(GroupWrite(groupID: group.id, content: text, employees: mentions))
    }

    public func retryGroup(_ id: UUID) async {
        guard let write = groupWrite, write.id == id,
              write.state == .notSent || write.state == .unconfirmed else { return }
        await submitGroup(write)
    }

    public func dismissGroupWrite(_ id: UUID) {
        guard groupWrite?.id == id, groupWrite?.state != .pending else { return }
        groupWrite = nil
    }

    func reconcile(groups: [DeskGroup]) {
        guard let write = groupWrite, write.state == .unconfirmed, write.groupID == nil,
              let match = groups.first(where: { $0.pairing == pairing && $0.requestID == write.id }) else { return }
        groupWrite?.state = .accepted(match.id)
    }

    func reconcile(group: DeskGroup, rows: [GroupMessage]) {
        guard let write = groupWrite, write.state == .unconfirmed,
              group.pairing == pairing, group.id == write.groupID,
              let match = rows.first(where: { $0.author == "human" && $0.request_id == write.id }) else { return }
        groupWrite?.state = .accepted(match.id)
    }

    // A fresh refusal can't disprove an earlier POST with a lost receipt.
    private func submitGroup(_ write: GroupWrite) async {
        guard paired, !sideRequestExpired, groupWrite == nil || groupWrite?.id == write.id else { return }
        groupWrite = write
        groupWrite?.state = .pending
        let scope = pairing
        var request = URLRequest(url: URL(string: origin + write.endpoint)!)
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        var posted = false
        var outcome: GroupWrite.State = .unconfirmed
        defer {
            if scope == pairing, groupWrite?.id == write.id { groupWrite?.state = outcome }
        }
        do {
            func response() async throws -> Data {
                try Task.checkCancellation()
                let (data, result) = try await send(request)
                guard scope == pairing, !sideRequestExpired, result.url == request.url else { throw ChatError.invalid }
                if result.statusCode == 401 { expireAfterSideRequest() }
                guard result.statusCode == 200 else {
                    if [400,403,404,409,413].contains(result.statusCode), write.state != .unconfirmed {
                        outcome = .rejected
                    }
                    throw ChatError(status: result.statusCode)
                }
                return data
            }
            let auth = try await response()
            request.httpBody = try write.payload(auth)
            request.httpMethod = "POST"
            request.setValue(origin, forHTTPHeaderField: "Origin")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            posted = true
            struct Receipt: Decodable { let id, receipt: String }
            let body = try await response()
            let receipt = try JSONDecoder().decode(Receipt.self, from: body)
            if receipt.receipt == "accepted", valid(receipt.id) { outcome = .accepted(receipt.id) }
        } catch {
            if !posted, write.state != .unconfirmed, outcome != .rejected { outcome = .notSent }
        }
    }
}

extension DeskSession {
    public func showGroup(_ route: GroupRoute?) {
        guard route != panel.route else { return }
        groupReadID = nil
        if route != nil {
            // A newer group selection supersedes any in-flight DM navigation.
            readID = nil
            stopTyping()
        }
        panel.route = route
        panel.messages = []
        panel.loaded = false
    }

    public func editGroup(_ draft: GroupDraft, at route: GroupRoute, pairing scope: UUID) {
        guard pairing == scope, panel.route == route else { return }
        panel.drafts[route] = draft
    }

    // Independent of the DM reader. A status-only change doesn't advance latest_id.
    public func pollGroups() async {
        guard paired, groupReadID == nil else { return }
        let id = UUID()
        groupReadID = id
        defer { if groupReadID == id { groupReadID = nil } }
        do {
            let list = try await readGroups()
            guard groupReadID == id else { return }
            panel.groups = list
            panel.enabled = true
            panel.problem = false
        } catch {
            guard groupReadID == id else { return }
            if let failure = error as? ChatError, failure == .missing || failure == .disabled {
                // Feature off. Keep the route so the DM composer never takes its place.
                panel.enabled = false
                panel.groups = []
                panel.messages = []
                panel.loaded = false
                panel.problem = false
            } else {
                panel.problem = true
            }
            return
        }
        guard let group = panel.selected else {
            panel.messages = []
            panel.loaded = false
            return
        }
        do {
            let rows = try await readTimeline(group)
            guard groupReadID == id else { return }
            panel.messages = rows
            panel.loaded = true
            if let write = groupWrite, write.groupID == group.id,
               case .accepted(let id) = write.state,
               rows.contains(where: { $0.id == id && $0.author == "human" && $0.request_id == write.id }) {
                groupWrite = nil
            }
        } catch {
            guard groupReadID == id else { return }
            if let failure = error as? ChatError, failure == .missing || failure == .disabled {
                panel.groups.removeAll { $0.id == group.id }
                panel.messages = []
                panel.loaded = false
            }
            panel.problem = true
        }
    }
}
