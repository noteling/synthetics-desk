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

    /// URLRequest's own default is 60 seconds, so only a request that names another limit gets it.
    static func configuration(for request: URLRequest) -> URLSessionConfiguration {
        let config = configuration()
        if request.timeoutInterval != 60 { config.timeoutIntervalForRequest = request.timeoutInterval }
        return config
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let session = URLSession(configuration: configuration(for: request), delegate: DeskTransport(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (body, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (body, http)
    }
}

@MainActor @Observable public final class DeskSession {
    private var port: UInt16 = 8766
    private var origin: String { "http://127.0.0.1:\(port)" }

    public var placeholder: String? {
        guard paired else { return busy ? "Connecting…" : "Connect Desk to your employees" }
        guard let inbox else { return busy ? "Loading inbox…" : "Inbox unavailable" }
        return message == nil && !pinsUnavailable && !inbox.questionsIncomplete && inbox.teamRows == nil &&
            inbox.needs_you.isEmpty && inbox.worth_noticing.isEmpty &&
            inbox.blockers.isEmpty && inbox.you_could.isEmpty ? "You’re all caught up" : nil
    }
    // One message is on the wire at a time. A stopped one holds back only its own person.
    private var sending: ChatSubmission?
    private var blocked = [String: ChatSubmission]()
    /// People whose stopped message is back in the box: what is sent next takes its place.
    /// With what he had already written there, which stays below every message put back.
    private var replacing = [String: String]()

    /// The message on its way, or else one that needs a decision, the open chat's first.
    public var outgoing: ChatSubmission? {
        sending ?? chat?.employee.flatMap { blocked[$0.id] } ?? unsent.first
    }
    /// The message in this chat that needs a decision before later ones can go.
    public func stopped(for employee: String) -> ChatSubmission? { blocked[employee] }
    /// One for each person with a stopped message.
    public var unsent: [ChatSubmission] {
        blocked.values.sorted { (recipient(of: $0), $0.employee) < (recipient(of: $1), $1.employee) }
    }
    private var cookie: String?
    public var paired: Bool { cookie != nil }
    public private(set) var busy = false {
        didSet {
            if busy { readID = nil; pinReadID = nil }
            else if sideRequestExpired { expireAfterSideRequest() }
        }
    }
    private var draining = false
    private var queued = [ChatSubmission]()
    private var accepted = [LocalBubble]()

    public func localBubbles(for employee: String) -> [LocalBubble] {
        guard employee == destination?.employee else { return [] }
        var rows = accepted.filter { $0.employee == employee }
        if let sending, sending.employee == employee { rows.append(LocalBubble(sending, .sending)) }
        if let held = blocked[employee] { rows.append(LocalBubble(held, .stopped)) }
        for item in queued where item.employee == employee {
            // Only behind another person's message: he need not know, it's just on its way.
            let first = !rows.contains { $0.status != .sent }
            rows.append(LocalBubble(item, first ? .sending : .waiting))
        }
        return rows
    }
    private var files = [Destination: DraftFile]()
    /// Messages that would be lost if this connection ended now.
    public var unsentCount: Int { blocked.count + queued.count }
    private var drafts = [Destination: String]()
    var fixing = [String: FixStep]()
    var approvals = [QuestionPin.ID: ApprovalState]()
    let ownerCheck: @MainActor (String) async -> OwnerCheck
    @ObservationIgnored private var pulse = TypingPulse()
    @ObservationIgnored private var idle: Task<Void, Never>?
    @ObservationIgnored private var signal: Task<Void, Never>?
    private var burst = UUID()
    private var sideRequestExpired = false
    var pairing = UUID()
    private var dots = ReplyDots()
    public var unread: Set<String> { dots.unread }

    public func viewed(_ reply: String, at target: Destination, active: Bool, visible: Bool) {
        guard target == destination, chatError == nil else { return }
        let replies = chat?.timeline.filter { $0.direction == .employee }.map(\.id) ?? []
        guard let index = replies.firstIndex(of: reply) else { return }
        dots.viewed(target.employee, reply: reply, earlier: Array(replies[..<index]), active: active, visible: visible)
    }

    /// The reply whose visibility counts as reading this chat: the newest one shown,
    /// whether or not the people list has caught up, or the one that list calls unread.
    public func watchesForReading(_ message: ChatMessage) -> Bool {
        guard message.direction == .employee, chatError == nil, let chat, let person = chat.employee else { return false }
        if dots.unread.contains(person.id), message.id == person.latest_reply_id { return true }
        return message.id == chat.timeline.last { $0.direction == .employee }?.id
            && !dots.hasSeen(person.id, reply: message.id)
    }

    // Kept apart from the chat so a stopped send still names its recipient when chat closes.
    private var names = [String: String]()
    public func recipient(of sent: ChatSubmission) -> String { names[sent.employee] ?? "unknown person" }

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
        case 404 where destination == target: await pollChat()
        default: break
        }
        return nil
    }

    /// Names from the last launch, shown until the first people read answers. Kept out of `chat`:
    /// nobody has confirmed them, and an empty `chat` is how Desk knows it still has to open it.
    public private(set) var savedPeople = [SavedPerson]()
    /// The names last written, or tried: a write that fails isn't repeated at every poll.
    @ObservationIgnored private var writtenPeople = [SavedPerson]()

    private func keepNames(_ people: [SavedPerson]) {
        if !savedPeople.isEmpty { savedPeople = [] }
        guard people != writtenPeople else { return }
        writeNames(people)
    }

    private func forgetNames() {
        savedPeople = []
        writeNames([])
    }

    /// Only into this connection's own item. Another open Desk may have connected again or disconnected since.
    private func writeNames(_ people: [SavedPerson]) {
        writtenPeople = people
        guard let store, var saved = try? store.load(), saved.cookie == cookie, saved.port == port else { return }
        let names = people.isEmpty ? nil : people
        guard saved.people != names else { return }
        saved.people = names
        try? store.update(saved)
    }

    private var readID: UUID?
    public private(set) var chat: Conversations?
    public private(set) var chatError: ChatError?
    var pinBoard = PinBoard()
    private var replies = [QuestionPin.ID: CardReply]()
    private var replyDrafts = [QuestionPin.ID: (employee: String, text: String)]()
    private var notices = [String: CardNotice]()
    /// What he answered on cards, by person: shown at once, until the service's own row for it is read.
    /// An older service has none, and then it stays until the connection ends. Memory only.
    private var answers = [String: [ChatMessage]]()

    /// The loaded messages, oldest first, with his card answers where they belong in time.
    public func transcript(of chat: Conversations) -> [ChatMessage] {
        var rows = chat.timeline
        guard let person = chat.employee, let history = chat.history else { return rows }
        for answer in answers[person.id] ?? [] {
            guard !chat.timeline.contains(where: { $0.request_id == answer.request_id }),
                  let written = MessageClock.date(answer.time) else { continue }
            // A time that can't be read says nothing against the order the service gave.
            let before = rows.lastIndex { row in MessageClock.date(row.time).map { $0 <= written } ?? true }
            // Older than everything loaded: it waits for the page it belongs to.
            if before == nil, history.older != nil { continue }
            rows.insert(answer, at: before.map { $0 + 1 } ?? 0)
        }
        return rows
    }

    public func pins(for employee: String) -> [QuestionPin] {
        pinBoard.rows.filter { $0.employee == employee }
    }

    public var settings = SettingsBoard()
    public private(set) var inbox: Inbox? {
        didSet {
            pinBoard.update(inbox)
            keepLostReplies()
        }
    }
    public private(set) var message: String? {
        didSet { if message != Reply.approvalRequired.description { approvalItem = nil } }
    }

    typealias Send = @MainActor (URLRequest) async throws -> (Data, HTTPURLResponse)
    private let send: Send

    private let store: (any SessionStore)?
    typealias Fetch = @Sendable () async throws -> ConnectCode
    private let fetch: Fetch?

    /// Without an `ownerCheck` nothing can be approved.
    public convenience init(store: (any SessionStore)? = nil, connector: Connector? = nil,
                            ownerCheck: @escaping @MainActor (String) async -> OwnerCheck = { _ in .unavailable }) {
        var fetch: Fetch?
        if let connector { fetch = { try await connector.fetch() } }
        self.init(store: store, fetch: fetch, ownerCheck: ownerCheck) { try await DeskTransport.send($0) }
    }

    private let sleepForIdle: @MainActor (Duration) async throws -> Void

    init(store: (any SessionStore)? = nil, fetch: Fetch? = nil,
         ownerCheck: @escaping @MainActor (String) async -> OwnerCheck = { _ in .unavailable },
         sleepForIdle: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         send: @escaping Send) {
        self.store = store
        self.fetch = fetch
        self.sleepForIdle = sleepForIdle
        self.ownerCheck = ownerCheck
        self.send = send
    }

    /// Reconnect with the session saved by an earlier launch. Only the server decides
    /// whether it is still good: until it says no, an unreachable desk keeps the session.
    public func resume() async {
        guard !busy, !paired, let store else { return }
        do {
            guard let saved = try store.load() else { return }
            port = saved.port
            cookie = saved.cookie
            savedPeople = saved.people ?? []
            writtenPeople = savedPeople
        } catch {
            message = "Desk couldn’t read its saved connection. Choose Connect."
            return
        }
        await chatRead(.start)
    }

    public var unreachable: Bool { paired && chat == nil && chatError == .unavailable }

    /// Foreground poll of the open conversation. Opens chat once the desk answers, for
    /// example after a login where Desk starts before the service.
    public func pollChat() async {
        guard readID == nil else { return }
        if unreachable { await chatRead(.start); return }
        guard !busy, editor == nil, paired else { return }
        await refreshHistory()
    }

    /// The Connect button. Only a click starts this: not a launch, an ended session or a disconnect.
    public func connect() async {
        guard !busy, !paired, let fetch else { return }
        busy = true
        message = nil
        let found: ConnectCode
        do { found = try await fetch() } catch {
            busy = false
            message = (error as? ConnectFailure ?? .command).description
            return
        }
        busy = false
        await openChat(found.code, port: String(found.port))
    }

    /// Setup just finished, after its own click. If it ended this login, nothing here can be used any more:
    /// forget it without asking the server, which already has.
    public func connect(afterSetup signedOut: Bool) async {
        // A read under way gets its answer, or its refusal, first.
        for _ in 0..<200 where busy { try? await Task.sleep(for: .milliseconds(100)) }
        guard !busy else { return }
        if signedOut, paired { clear() }
        await connect()
    }

    func openChat(_ code: String, port: String) async {
        guard !busy, !paired else { return }
        await connect(code, port: port)
        await chatRead(.start)
    }

    func pair(_ code: String, port: String = "8766") async {
        guard !busy, !paired else { return }
        await connect(code, port: port)
        await refresh()
    }

    /// Development mode only. A normal Desk service has no such route and refuses it.
    public func openDevelopment(as person: Development.Person, port: String = Development.port) async {
        guard !busy, !paired else { return }
        await connect(to: "/development/connect", form: "who=" + person.rawValue, port: port,
                      offline: "Start the Desk development service on this Mac, then choose Connect.",
                      refused: "That isn’t a Desk development service.")
        await chatRead(.start)
    }

    private func connect(_ code: String, port: String) async {
        guard !code.isEmpty else { return }
        let escaped = code.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        // Ask for a session that lasts while it's used. Older engines ignore this and keep 12 hours.
        await connect(to: "/pair", form: "code=\(escaped)&keep=1", port: port,
                      offline: "The Desk service isn’t answering. Choose Set Up to start it again.",
                      refused: "The Desk service didn’t accept the connection. Choose Connect to try again.")
    }

    private func connect(to path: String, form: String, port input: String, offline: String, refused: String) async {
        guard !busy, !paired else { return }
        guard input.utf8.allSatisfy({ (48...57).contains($0) }),
              let number = UInt16(input), number > 0 else {
            message = "Enter a port from 1 to 65535."
            return
        }
        port = number
        busy = true
        defer { busy = false }
        message = nil
        var request = URLRequest(url: URL(string: origin + path)!)
        request.httpMethod = "POST"
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(form.utf8)
        guard let (_, response) = try? await send(request) else {
            message = offline
            return
        }
        guard response.url == request.url, response.statusCode == 303,
              let header = response.value(forHTTPHeaderField: "Set-Cookie"),
              let value = header.split(separator: ";").first,
              let session = SavedSession(cookie: String(value), port: port) else {
            message = refused
            return
        }
        cookie = session.cookie
        do { try store?.save(session) } catch {
            message = "Connected, but Desk couldn’t save this connection. You’ll need to choose Connect again after you quit."
        }
    }

    public func refresh() async {
        guard !busy, paired, editor == nil else { return }
        busy = true
        defer { busy = false }
        await loadInbox()
    }

    // Date both sources from request start, not completion: a suspended read
    // must not make an old status look new.
    var sidebarTime: () -> ContinuousClock.Instant = { .now }
    private var statuses = StatusBoard()

    /// The last known status, marked once it's old. Unavailable only for a person Desk can't read.
    public func light(for person: ChatEmployee, at now: ContinuousClock.Instant = .now) -> EmployeeLight {
        statuses.light(for: person, at: now)
    }

    /// A fix went through: what was read before it no longer holds, and neither does a read still under way.
    func statusChanged(for employee: String) {
        statuses.fixed(employee, at: sidebarTime())
        pinReadID = nil
    }

    public func statusAge(at now: ContinuousClock.Instant = .now) -> String? { statuses.age(at: now) }

    private var pinReadID: UUID?
    public private(set) var pinsUnavailable = false

    // A background inbox read neither takes the composer lock nor displaces
    // chat history. Exclusive requests invalidate it before suspension.
    public func pollPins() async {
        guard !openingPeople, paired, !busy, editor == nil, pinReadID == nil else { return }
        let id = UUID()
        pinReadID = id
        defer { if pinReadID == id { pinReadID = nil } }
        await loadInbox(poll: id)
    }

    private func loadInbox(poll: UUID? = nil) async {
        let started = sidebarTime()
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
            if (400..<500).contains(response.statusCode) {
                inbox = nil
                statuses.forgetInbox()
            }
            guard response.statusCode == 200 else { throw URLError(.badServerResponse) }
            inbox = nil
            inbox = try JSONDecoder().decode(Inbox.self, from: data).validated()
            statuses.update(inbox: inbox, at: started)
            pinsUnavailable = false
            // Only an unchanged, uniquely writable row keeps the note about its approval.
            if poll == nil || approvalItem.map({ inbox?.containsUniqueTarget($0) != true }) == true {
                message = nil
            }
        } catch {
            guard poll == pinReadID else { return }
            pinsUnavailable = true
            if approvalItem != nil { message = nil }
            if poll != nil { return }
            message = "The Desk service isn’t answering. Choose Refresh. If that doesn’t help, choose Set Up Again… in the ••• menu."
        }
    }

    public struct Editor: Identifiable {
        public let id = UUID()
        public let itemID, employee: String
        public let suggestion: Bool
        public let question: Question
        fileprivate let key: QuestionPin.ID
        fileprivate let url: URL
    }

    public private(set) var editor: Editor?
    public private(set) var result: Reply?

    /// The approval that `message` is about, so the message goes when the request does.
    private var approvalItem: Item?
    public struct Recovery {
        public let home, answer: String
        /// It was sent, but nobody knows whether it arrived.
        public var maybeSent = false
        public var title: String {
            maybeSent ? "Your answer to " + home + " may already have been sent · Check the chat before sending it again"
                : "Draft for " + home + " · Copy before dismissing"
        }
    }
    public private(set) var recovery: Recovery?
    public func dismissRecovery() { recovery = nil }

    public func openPin(_ item: Item) async {
        guard paired, !busy, editor == nil, recovery == nil else { return }
        guard let employee = chat?.employee,
              pins(for: employee.id).contains(where: { $0.item == item }) else {
            message = "Question changed or unavailable. Try Refresh."
            return
        }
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
        approvalItem = nil
        message = nil
        defer {
            if editor == nil && message == nil { message = "Couldn’t open this question. Try Refresh." }
        }
        guard let (data, response) = try? await send(request), response.url == url else { return }
        guard response.statusCode == 200 else {
            let failure = Reply(status: response.statusCode, body: data, submitted: Data())
            if case .unconfirmed = failure { return }
            if failure == .refresh {
                await refreshAfterRefusal()
                return
            }
            if failure == .pairAgain { clear() }
            if failure == .approvalRequired {
                approvalItem = item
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
        editor = Editor(itemID: item.id, employee: item.employee,
                        suggestion: inbox?.you_could.contains(item) == true,
                        question: question, key: .init(item), url: url)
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
            await refreshAfterRefusal()
            if paired && reply != .refresh {
                message = reply == .conflict ? reply.description : "Answer refused. Check the inbox."
            }
        } else if reply == .refresh {
            await refreshAfterRefusal()
        } else if reply == .pairAgain {
            clear()
            message = reply.description
        } else {
            result = reply
        }
    }

    // Called while busy: no other editor can open during the reload.
    private func refreshAfterRefusal() async {
        editor = nil
        result = nil
        inbox = nil
        await loadInbox()
        if paired {
            message = message.map { "Question unavailable; refresh failed. " + $0 }
                ?? "Question unavailable. Inbox refreshed."
        }
    }

    // Navigation can displace a poll, never vice versa. Exclusive operations
    // invalidate reads before suspension, including inbox and answer requests.
    public func chatRead(_ action: ChatRead) async {
        guard canNavigate else { return }
        if busy, case .employee = action {} else if busy { return }
        await readChat(action)
    }

    /// A message on its way keeps its own recipient, so choosing someone else needn't wait for it.
    public var canNavigate: Bool { editor == nil && (!busy || draining) }

    /// True while the selected person's messages have not arrived yet.
    public var loadingHistory: Bool { chat?.employee != nil && chat?.history == nil }

    private func readChat(_ action: ChatRead) async {
        guard paired else { return }
        if action == .start {
            await start()
            return
        }
        guard let chat else { return }
        switch action {
        case .start: return
        case .employee(let id):
            // Another click on the person already loading must not start over.
            if id == chat.employee?.id && readID != nil { return }
            stopTyping(leavingFor: id)
            do { try self.chat?.show(id) } catch { readFailed(error); return }
            chatError = nil // It was about the person just left.
            await readHistory { try await $0.refreshedHistory(using: $1) }
        case .moreHistory:
            await readHistory { try await $0.olderHistory(using: $1) }
        case .moreEmployees:
            await readPeople { try await $0.morePeople(using: $1) }
        case .poll:
            guard readID == nil else { return }
            await refreshHistory()
            if chatError == nil { await pollPeople() }
        }
    }

    private func refreshHistory() async {
        await readHistory { try await $0.refreshedHistory(using: $1) }
    }

    private var openingID: UUID?
    /// The first people list is on its way. Needs-you waits for it, so the two don't slow each other down.
    public var openingPeople: Bool { openingID != nil }

    private func start() async {
        let id = UUID(), started = sidebarTime()
        openingID = chat == nil ? id : nil
        defer { if openingID == id { openingID = nil } }
        readID = id
        peopleReadID = nil
        do {
            let people = try await Conversations.people(using: reader { self.readID == id })
            guard readID == id else { return }
            chat = Conversations(people: people, replacing: chat)
            loaded(people, at: started)
            openingID = nil // Not after the messages below: the list is what Needs-you waits for.
        } catch {
            guard readID == id else { return }
            readID = nil
            if (error as? ChatError)?.refused == true { forgetNames() }
            readFailed(error)
            return
        }
        // The people are on screen now. Only their messages are still loading.
        await readHistory { try await $0.refreshedHistory(fresh: true, using: $1) }
    }

    private func reader(_ current: @escaping @MainActor () -> Bool) -> Conversations.Read {
        { path in
            guard current() else { throw CancellationError() }
            var request = URLRequest(url: URL(string: self.origin + path)!)
            request.setValue(self.cookie, forHTTPHeaderField: "Cookie")
            let (data, response) = try await self.send(request)
            guard current() else { throw CancellationError() }
            guard response.url == request.url else { throw ChatError.invalid }
            guard response.statusCode == 200 else { throw ChatError(status: response.statusCode) }
            return data
        }
    }

    // One read at a time owns the open conversation. Selecting someone else
    // takes it over, so a late reply can never land under another name.
    private func readHistory(_ load: @MainActor (Conversations, Conversations.Read) async throws
                             -> Conversations.History?) async {
        guard let chat else { return }
        let id = UUID(), asked = chat.employee?.id
        readID = id
        defer { if readID == id { readID = nil } }
        do {
            let page = try await load(chat, reader { self.readID == id })
            // The people list can find out first that they left.
            guard readID == id, self.chat?.employee?.id == asked else { return }
            if let page { self.chat?.replace(history: page) }
            guard let updated = self.chat, let employee = updated.employee else { return }
            // A stale poll is not an echo. Keep accepted previews until
            // their human rows arrive.
            let echoed = Set(updated.timeline.filter { $0.direction == .human }.map(\.id))
            accepted.removeAll { $0.acceptedID.map(echoed.contains) == true }
            if let held = blocked[employee.id],
               updated.timeline.contains(where: { held.matches($0, employee: employee.id) }) {
                holdNext(after: held)
            }
            chatError = nil
        } catch {
            guard readID == id else { return }
            // They left meanwhile, so what went wrong with their chat no longer matters. An ended login does.
            if error as? ChatError != .expired, self.chat != nil, self.chat?.employee?.id != asked { return }
            if case .missing? = error as? ChatError, await openPersonLeft(id) { return }
            guard readID == id else { return }
            readFailed(error)
        }
    }

    /// No such chat: whoever is open may have just left the list. Then only their chat closes, not everyone's.
    /// False when the list still names them, so it is an error after all.
    private func openPersonLeft(_ id: UUID) async -> Bool {
        guard let chat, let open = chat.employee else { return false }
        let started = sidebarTime()
        do {
            let page = try await chat.refreshedPeople(using: reader { self.readID == id })
            // The usual list read runs beside this one and can have closed it already.
            guard readID == id, self.chat?.employee?.id == open.id else { return true }
            guard !page.rows.contains(where: { $0.id == open.id }) else { return false }
            try self.chat?.replace(people: page)
            stopTyping()
            loaded(page, at: started)
            chatError = nil
            return true
        } catch ChatError.expired {
            if readID == id { readFailed(ChatError.expired) }
            return true
        } catch let error as ChatError where error != .unavailable { return false
        } catch { return true } // No list right now, so nobody knows. The next poll asks again.
    }

    private var peopleReadID: UUID?

    /// Foreground poll for the people list. It never holds up the open conversation.
    public func pollPeople() async {
        guard paired, chat != nil, peopleReadID == nil else { return }
        await readPeople { try await $0.refreshedPeople(using: $1) }
    }

    private func readPeople(_ load: @MainActor (Conversations, Conversations.Read) async throws
                            -> Conversations.People) async {
        guard let chat else { return }
        let id = UUID(), started = sidebarTime()
        peopleReadID = id
        defer { if peopleReadID == id { peopleReadID = nil } }
        do {
            let page = try await load(chat, reader { self.peopleReadID == id })
            guard peopleReadID == id else { return }
            try self.chat?.replace(people: page)
            if self.chat?.employee == nil {
                stopTyping()
                if chatError == .unavailable { chatError = nil } // It was about the chat that just closed.
            }
            loaded(page, at: started)
        } catch {
            guard peopleReadID == id else { return }
            if (error as? ChatError)?.refused == true { forgetNames() }
            switch error as? ChatError ?? .unavailable {
            case .unavailable: break // Late, not gone: the last status stays and ages.
            case .expired: expireAfterSideRequest()
            // Let a send finish first. The next poll reports it again.
            case _ where busy || editor != nil: break
            default: readFailed(error)
            }
        }
    }

    private func loaded(_ people: Conversations.People, at started: ContinuousClock.Instant) {
        names.merge(people.rows.map { ($0.id, $0.name) }) { $1 }
        dots.refresh(people.rows)
        statuses.update(people: people.rows, at: started)
        keepNames(SavedPerson.list(people.rows))
    }

    private func readFailed(_ error: any Error) {
        let failure = error as? ChatError ?? .unavailable
        if failure == .expired {
            clear()
            message = failure.description
            return
        }
        stopTyping()
        if failure != .unavailable {
            readID = nil
            peopleReadID = nil
            chat = nil
            accepted.removeAll()
            answers.removeAll()
            dots = ReplyDots()
            statuses.forgetPeople()
        }
        chatError = failure
    }

    /// Forgets the session here first, then asks the server to end it. The second part is
    /// best effort: an unreachable server ends it after 30 days unused, or at logout-all.
    public func disconnect() {
        guard !busy, let cookie else { return }
        var request = URLRequest(url: URL(string: origin + "/api/v1/disconnect")!)
        request.httpMethod = "POST"
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.httpBody = Data()
        if !clear() {
            message = "Disconnected, but Desk couldn’t remove its saved connection. Delete “Synthetics Desk connection” in Keychain Access."
        }
        ending = Task { [send] in _ = try? await send(request) }
    }
    @ObservationIgnored private(set) var ending: Task<Void, Never>?

    /// Every caller has learned that this session is over, so the saved copy goes too.
    /// False when that copy couldn't be removed.
    @discardableResult private func clear() -> Bool {
        var removed = true
        do { try store?.remove() } catch { removed = false }
        delivered.removeAll()
        displaying.removeAll()
        idle?.cancel()
        signal?.cancel()
        signal = nil
        pulse = TypingPulse()
        sideRequestExpired = false
        recovery = nil
        approvalItem = nil
        pinReadID = nil
        pinsUnavailable = false
        pinBoard = PinBoard()
        pairing = UUID()
        names.removeAll()
        savedPeople = []
        writtenPeople = []
        dots = ReplyDots()
        files.removeAll()
        drafts.removeAll()
        accepted.removeAll()
        queued.removeAll()
        draining = false
        sending = nil
        blocked.removeAll()
        replacing.removeAll()
        replies.removeAll()
        replyDrafts.removeAll()
        notices.removeAll()
        answers.removeAll()
        fixing.removeAll()
        approvals.removeAll()
        editor = nil
        result = nil
        cookie = nil
        peopleReadID = nil
        statuses = StatusBoard()
        inbox = nil
        message = nil
        readID = nil
        chat = nil
        chatError = nil
        settings = SettingsBoard()
        return removed
    }
}

extension DeskSession {
    public func sendChat(employee: String, thread: String?, text: String) async {
        guard paired, !busy, editor == nil, blocked[employee] == nil,
              valid(employee), thread.map(valid) ?? true,
              ChatSubmission.allowed(text) else { return }
        await drain(ChatSubmission(employee: employee, thread: thread, text: text))
    }

    private func undecided(_ id: UUID) -> ChatSubmission? {
        guard !busy || draining else { return nil }
        return blocked.values.first { $0.id == id }
    }

    public func dismissChat(_ id: UUID) {
        guard let held = undecided(id) else { return }
        holdNext(after: held)
    }

    /// Never for a message that may have arrived: a changed copy would be a second message.
    public func canEdit(_ sent: ChatSubmission) -> Bool {
        guard sent.state != .unconfirmed, let target = destination, target.employee == sent.employee
        else { return false }
        return sent.file == nil || files[target] == nil
    }

    /// Put a message that wasn't sent back in the box, above anything already written there
    /// but below an earlier message he put back before it.
    public func editChat(_ id: UUID) {
        guard editor == nil, let held = undecided(id), canEdit(held), let target = destination else { return }
        let now = draft(at: target), before = replacing[held.employee]
        var parts = [held.text, now]
        if let before {
            // If he changed what he had written, there's no telling where it starts: this one goes last.
            // Ending the same isn't enough: words added in front of it would be cut off from it.
            let known = now.hasSuffix(before) && (before.isEmpty || now == before
                || now.dropLast(before.count).hasSuffix("\n\n"))
            var above = known ? String(now.dropLast(before.count)) : now
            if known, above.hasSuffix("\n\n") { above.removeLast(2) }
            parts = [above, held.text, known ? before : ""]
        }
        holdNext(after: held)
        if blocked[held.employee] != nil { replacing[held.employee] = before ?? now }
        if let file = held.file { files[target] = file }
        drafts[target] = parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    // A dismissal or a late history echo isn't consent to resume a stopped batch.
    private func holdNext(after sent: ChatSubmission) {
        blocked[sent.employee] = nil
        replacing[sent.employee] = nil
        follow(sent.employee, thread: sent.thread)
        guard let index = queued.firstIndex(where: { $0.employee == sent.employee }) else { return }
        var next = queued.remove(at: index)
        next.state = .held
        blocked[sent.employee] = next
    }

    // Later messages to the same person join the conversation the last one landed in.
    private func follow(_ employee: String, thread: String?) {
        for index in queued.indices where queued[index].employee == employee { queued[index].thread = thread }
    }

    public func retryChat() async {
        guard let held = outgoing, held.state == .unconfirmed else { return }
        await retrySubmission(held.id)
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
                    sending?.uploadRefusal = DraftFile.uploadRefusal(status: response.statusCode, body: data)
                }
                return nil
            }
            if method == "POST" { return try file.verifiedHandle(data) }
            request = try file.upload(request, auth: data, origin: origin, id: submission.uploadID)
        }
        throw ChatError.invalid
    }

    private func transmit(_ submission: ChatSubmission, retry: Bool) async {
        sending = submission
        sending?.state = .pending
        var request = URLRequest(url: URL(string: origin + "/api/v1/chat/" + submission.employee + "/send")!)
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        var posted = false
        do {
            var submission = submission
            if let file = submission.file, submission.handle == nil {
                guard let handle = try await stage(file, for: submission) else { return }
                submission.handle = handle
                sending?.handle = handle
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
            sending?.state = submission.receipt(body)
        } catch {
            sending?.state = posted || retry ? .unconfirmed : .notSent
        }
    }

    private func chatFailure(_ status: Int, posted: Bool, retry: Bool) {
        if status == 401 {
            clear()
            message = ChatError.expired.description
        } else if [400,403,404,409,413,415,507].contains(status) && !retry {
            sending?.state = .rejected(status)
        } else {
            sending?.state = posted || retry ? .unconfirmed : .notSent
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
        guard let employee = chat?.employee else { return nil }
        return Destination(pairing: pairing, employee: employee.id)
    }

    public func edit(_ text: String, at target: Destination) {
        guard editor == nil, target == destination else { return }
        guard !text.utf8.elementsEqual(draft(at: target).utf8) else { return }
        drafts[target] = text.isEmpty ? nil : text
        guard !text.isEmpty, chatError == nil else { stopTyping(); return }
        if pulse.edit(at: .now) { enqueueTyping(true, target) }
        idle?.cancel()
        idle = Task { [weak self, sleepForIdle] in
            do { try await sleepForIdle(.seconds(3)) } catch { return }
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
        paired && editor == nil && (!busy || draining)
    }

    public func compose(_ target: Destination) async {
        let text = draft(at: target), file = files[target]
        guard target == destination, canCompose, valid(target.employee),
              ChatSubmission.allowed(text, file: file) else { return }
        files[target] = nil
        stopTyping()
        drafts[target] = nil
        var item = ChatSubmission(employee: target.employee, thread: nil, text: text, file: file)
        if replacing.removeValue(forKey: target.employee) != nil, let next = blocked.removeValue(forKey: target.employee) {
            // The corrected message goes out in its old place, and those behind it follow.
            item.thread = next.thread
            queued.insert(next, at: 0)
            guard draining else { await drain(item); return }
            queued.insert(item, at: 0)
        } else if draining || blocked[target.employee] != nil {
            queued.append(item)
        } else {
            await drain(item)
        }
    }

    public func retrySubmission(_ id: UUID) async {
        guard paired, editor == nil, let held = undecided(id), held.canRetry else { return }
        blocked[held.employee] = nil
        replacing[held.employee] = nil
        guard draining else { await drain(held); return }
        queued.insert(held, at: 0)
    }

    // Only the conversation: waiting for everyone's status here kept the
    // people list locked. A person chosen meanwhile is already loading.
    private func refreshAfterSend() async {
        guard paired, readID == nil else { return }
        await refreshHistory()
    }

    // Only one loop owns the wire. A failure stops the messages behind it to the
    // same person; everyone else's still go out.
    private func drain(_ first: ChatSubmission) async {
        busy = true
        draining = true
        var next = first
        while true {
            await transmit(next, retry: next.state == .unconfirmed)
            guard let sent = sending else { break } // The session ended, and everything unsent with it.
            sending = nil
            if case .accepted(let thread, let id) = sent.state {
                accepted.append(LocalBubble(sent, .sent, acceptedID: id))
                follow(sent.employee, thread: thread)
            } else {
                blocked[sent.employee] = sent
            }
            guard let index = queued.firstIndex(where: { blocked[$0.employee] == nil }) else { break }
            next = queued.remove(at: index)
        }
        // The message has its answer. Reading the chat again must not keep Desk locked.
        draining = false
        busy = false
        await refreshAfterSend()
    }
}

extension DeskSession {
    private func stopTyping(leavingFor id: String) {
        if id != destination?.employee { stopTyping() }
    }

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

    struct SideReply {
        let status: Int // 0 when no reply came
        let body: Data
    }

    /// One request beside the chat, with this session's cookie. Nil once the session it was for is over.
    func sideRequest(_ path: String, post body: Data? = nil, limit: TimeInterval? = nil) async -> SideReply? {
        let session = pairing
        var request = URLRequest(url: URL(string: origin + path)!)
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        if let limit { request.timeoutInterval = limit }
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue(origin, forHTTPHeaderField: "Origin")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let reply = try? await send(request)
        guard pairing == session, paired else { return nil }
        guard let (data, response) = reply, response.url == request.url else { return SideReply(status: 0, body: Data()) }
        guard response.statusCode != 401 else { expireAfterSideRequest(); return nil }
        return SideReply(status: response.statusCode, body: data)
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
        await refreshHistory()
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
            guard let file = try? DraftFile(name: media.name, bytes: bytes, declared: media.mime),
                  media.matches(file) else { return nil }
            return file
        }.value
        return current() ? verified : nil
    }
}

/// An answer on its way from a "Needs you" card.
public struct CardReply {
    public enum State: Equatable { case sending, unconfirmed, failed(String) }
    let request = UUID()
    let written = Date()
    let question, title: String
    public let text: String
    public let done: Bool
    public internal(set) var state = State.sending

    public var problem: String? {
        switch state {
        case .sending: nil
        case .unconfirmed: "Not sure this arrived. Trying again can’t send it twice."
        case .failed(let reason): reason
        }
    }
}

extension ChatMessage {
    init(_ reply: CardReply) {
        let clock = ISO8601DateFormatter()
        clock.formatOptions.insert(.withFractionalSeconds)
        self.init(id: "answer-" + reply.request.uuidString, time: clock.string(from: reply.written),
                  text: reply.text, channel: "Desk", direction: .human, kind: .message, receipt: .accepted,
                  parent: nil, request_id: reply.request,
                  answered: Answered(title: reply.title, done: reply.done))
    }
}

public struct CardNotice {
    let id = UUID()
    public let sent: Bool
    /// The service's own words about an approval.
    var words: String?
    public func text(_ name: String) -> String {
        if let words { return words }
        return sent ? "Sent to " + name : "This request was already answered or withdrawn, so your answer wasn’t sent."
    }
}

// Separate from the message queue: an answer neither waits for a chat message nor holds one up.
extension DeskSession {
    public func reply(to pin: QuestionPin) -> CardReply? { replies[pin.id] }
    public func replyDraft(for pin: QuestionPin) -> String { replyDrafts[pin.id]?.text ?? "" }

    public func editReply(_ text: String, for pin: QuestionPin) {
        // An answer that may have arrived can only be tried again as it was.
        guard paired, replies[pin.id].map({ $0.state != .sending && $0.state != .unconfirmed }) ?? true else { return }
        replies[pin.id] = nil
        if text.isEmpty { replyDrafts[pin.id] = nil } else {
            replyDrafts[pin.id] = (employee: pin.employee, text: text)
        }
    }

    /// What became of the last answer to this person, for a few seconds after its card is gone.
    public func notice(for employee: String) -> CardNotice? { notices[employee] }

    public func canSendReply(_ pin: QuestionPin, done: Bool) -> Bool {
        guard let item = pin.item, item.canReply, !done || item.asksToDo else { return false }
        if case .sending? = replies[pin.id]?.state { return false }
        if case .unconfirmed? = replies[pin.id]?.state { return false }
        let text = replyDraft(for: pin).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? done : text.utf8.count <= 8192 && !text.utf8.contains(0)
    }

    public func sendReply(_ pin: QuestionPin, done: Bool) async {
        guard paired, canSendReply(pin, done: done) else { return }
        let text = replyDraft(for: pin).trimmingCharacters(in: .whitespacesAndNewlines)
        replies[pin.id] = CardReply(question: pin.id.question, title: pin.item?.title ?? "", text: text, done: done)
        await deliverReply(pin)
    }

    public func retryReply(_ pin: QuestionPin) async {
        guard paired, replies[pin.id]?.state == .unconfirmed else { return }
        replies[pin.id]?.state = .sending
        await deliverReply(pin, sentBefore: true)
    }

    private func deliverReply(_ pin: QuestionPin, sentBefore: Bool = false) async {
        guard let reply = replies[pin.id] else { return }
        let session = pairing
        var maybeSaved = sentBefore, outcome = ReplyOutcome.unreachable
        // A lost connection says nothing about whether it was saved. The same request again does,
        // and can't save it twice.
        for _ in 0..<2 {
            outcome = await postReply(reply, to: pin.employee)
            guard pairing == session, paired else { return }
            if outcome == .lost { maybeSaved = true; continue }
            break
        }
        switch outcome {
        case .expired:
            expireAfterSideRequest()
        case .saved:
            answers[pin.employee, default: []].append(ChatMessage(reply))
            pinBoard.accept(pin.id)
            replies[pin.id] = nil
            replyDrafts[pin.id] = nil
            show(CardNotice(sent: true), for: pin.employee, .seconds(4))
            await pollPins()
        case .closed:
            pinBoard.accept(pin.id)
            replies[pin.id] = nil
            keepLostReply(pin.id)
            show(CardNotice(sent: false), for: pin.employee, .seconds(10))
        case .lost, .unreachable, .refused:
            if maybeSaved {
                replies[pin.id]?.state = .unconfirmed
            } else {
                replies[pin.id]?.state = .failed(outcome == .refused
                    ? "Not sent. The service refused this answer." : "Not sent. Desk couldn’t reach the service on this Mac.")
            }
        }
    }

    private enum ReplyOutcome { case saved, closed, refused, expired, lost, unreachable }

    private func postReply(_ reply: CardReply, to employee: String) async -> ReplyOutcome {
        let url = URL(string: origin + "/api/v1/chat/" + employee + "/answer")!
        var request = URLRequest(url: url)
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        struct Auth: Decodable { let nonce, token: String }
        struct Receipt: Decodable { let question, receipt: String }
        struct Body: Encodable {
            let nonce, token, question, text, request_id: String
            let done: Bool
        }
        func outcome(_ status: Int) -> ReplyOutcome {
            switch status {
            case 401: .expired
            case 404, 410: .closed
            case 400..<500: .refused
            default: .unreachable
            }
        }
        guard let (data, response) = try? await send(request), response.url == url else { return .unreachable }
        // Before the answer itself, 404 is about the person, not the question.
        guard response.statusCode == 200 else {
            return response.statusCode == 404 ? .refused : outcome(response.statusCode)
        }
        guard let auth = try? JSONDecoder().decode(Auth.self, from: data), !auth.nonce.isEmpty, !auth.token.isEmpty,
              let body = try? JSONEncoder().encode(Body(nonce: auth.nonce, token: auth.token, question: reply.question,
                                                        text: reply.text, request_id: reply.request.uuidString,
                                                        done: reply.done)) else { return .unreachable }
        request.httpMethod = "POST"
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        guard let (bytes, answer) = try? await send(request), answer.url == url else { return .lost }
        guard answer.statusCode == 200 else {
            return answer.statusCode >= 500 ? .lost : outcome(answer.statusCode)
        }
        guard let receipt = try? JSONDecoder().decode(Receipt.self, from: bytes),
              receipt.receipt == "answered", receipt.question == reply.question else { return .lost }
        return .saved
    }

    func show(_ notice: CardNotice, for employee: String, _ time: Duration) {
        notices[employee] = notice
        Task { [weak self] in
            try? await Task.sleep(for: time)
            guard let self, self.notices[employee]?.id == notice.id else { return }
            self.notices[employee] = nil
        }
    }

    // A request closed elsewhere takes its card away. What he had written on it stays to copy.
    private func keepLostReplies() {
        let open = Set(pinBoard.rows.map(\.id))
        for key in replyDrafts.keys where !open.contains(key) {
            if case .sending? = replies[key]?.state { continue }
            keepLostReply(key)
        }
    }

    private func keepLostReply(_ key: QuestionPin.ID) {
        // While another draft is shown, this one waits, and so does what is known about it.
        guard recovery == nil, let draft = replyDrafts.removeValue(forKey: key) else { return }
        let state = replies.removeValue(forKey: key)?.state
        recovery = Recovery(home: names[draft.employee] ?? key.home, answer: draft.text,
                            maybeSent: state == .unconfirmed)
    }
}
