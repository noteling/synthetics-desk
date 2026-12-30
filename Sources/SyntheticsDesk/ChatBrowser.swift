import DeskCore
import SwiftUI

struct ChatBrowser: View {
    @Environment(\.scenePhase) private var phase
    @State private var window = ChatWindow()
    /// The person whose chat he scrolled away from its end.
    @State private var readingBack: String?
    /// Counts size changes that are still settling. 0 when there are none.
    @State private var settling = 0
    let chat: Conversations
    let desk: DeskSession?
    let navigate: (ChatRead) -> Void
    let admin: () -> Void
    /// Chat or Admin, and the menu: they share the line with the person's name.
    var controls = AnyView(EmptyView())

    private var navigationLocked: Bool { desk?.canNavigate == false }

    var body: some View {
        GeometryReader { geometry in
            browser(maximum: geometry.size.height * 0.5)
        }
        // Only behind the chat. By default a background also fills the title area, over any line shown above.
        .background(DeskStyle.page, ignoresSafeAreaEdges: [])
    }

    private func light(_ person: ChatEmployee) -> EmployeeLight {
        desk?.light(for: person) ?? SidebarLights(nil).light(for: person, at: .now)
    }

    private func browser(maximum: CGFloat) -> some View {
        HStack(spacing: 0) {
            // Age even if both network tasks are suspended.
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                EmployeeSidebar(people: chat.employees.rows, sample: desk == nil, selected: chat.employee?.id,
                                more: chat.employees.older != nil, light: light,
                                statusAge: desk?.statusAge(),
                                unread: desk?.unread ?? [], pins: { desk?.pins(for: $0).count ?? 0 },
                                unsent: Set(desk?.unsent.map(\.employee) ?? []), navigate: navigate)
            }
            .disabled(navigationLocked)
            Divider()
            VStack(spacing: 0) {
                header
                Divider()
                if let person = chat.employee {
                    if let desk {
                        FixBar(desk: desk, person: person).id(person.id)
                        QuestionShelf(desk: desk, person: person, maximum: maximum)
                            .id(person.id)
                    }
                    transcript(person).disabled(navigationLocked)
                    if desk?.chatError == nil, let activity = person.typing(at: .now) {
                        HStack(spacing: 8) {
                            Avatar(person, size: 20)
                            Text(activity).font(DeskStyle.small).foregroundStyle(DeskStyle.quiet)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16).padding(.bottom, 8)
                    }
                    box(person, maximum: maximum)
                } else if let left = chat.left {
                    ContentUnavailableView {
                        PageTitle("\(left.name) isn’t in Desk any more", systemImage: "person.slash")
                    } description: {
                        Text(chat.employees.rows.isEmpty
                             ? "People appear here once chat is turned on for them."
                             : "Choose someone else on the left.")
                    }.fillsPage()
                } else {
                    ContentUnavailableView("Nobody to chat with yet", systemImage: "person.2",
                                           description: Text("People appear here once chat is turned on for them."))
                        .fillsPage()
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            if let person = chat.employee {
                Avatar(person, size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(person.name).font(DeskStyle.title).lineLimit(1)
                    if desk != nil {
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            Text(light(person).words).font(DeskStyle.small)
                                .foregroundStyle(DeskStyle.quiet).lineLimit(1)
                        }
                    }
                }
            }
            Spacer(minLength: 8)
            controls
        }
        .padding(.horizontal, 16).frame(height: 50)
    }

    @ViewBuilder private func box(_ person: ChatEmployee, maximum: CGFloat) -> some View {
        if let desk {
            if desk.editor == nil, let target = desk.destination {
                AttachmentComposer(desk: desk, target: target, name: person.name, maximum: maximum)
                    .id(target)
            }
        } else {
            Text("This is a sample, so you can’t write here.")
                .font(DeskStyle.text).foregroundStyle(DeskStyle.quiet)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(DeskStyle.line) }
                .padding(.horizontal, 16).padding(.bottom, 14)
        }
    }

    private func transcript(_ person: ChatEmployee) -> some View {
        GeometryReader { viewport in
            messages(person, height: viewport.size.height)
        }
        .onChange(of: person.id) { follow() }
    }

    /// Show the newest messages and stay with them.
    private func follow() {
        window.latest()
        readingBack = nil
    }

    /// Less room or longer lines can push the end out of view, and the scroll anchor doesn't bring it back.
    /// The old position also returns a moment after a new size, which looks just like him scrolling up.
    private func keepEnd(_ reader: ScrollViewProxy) {
        settling += 1
        let mine = settling
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            guard settling == mine else { return } // a newer size does it
            reader.scrollTo("messages", anchor: .bottom)
            settling = 0
        }
    }

    @ViewBuilder private func messages(_ person: ChatEmployee, height: CGFloat) -> some View {
        let local = desk?.localBubbles(for: person.id) ?? []
        let rows = desk?.transcript(of: chat) ?? chat.timeline
        if desk?.loadingHistory != true, rows.isEmpty, local.isEmpty {
            VStack(spacing: 12) {
                Avatar(person, size: 56)
                Text(desk == nil ? "No messages in this sample" : "Say hello to \(person.name)")
                    .font(.system(size: 18, weight: .semibold))
                if desk != nil {
                    Text("You haven’t written to each other yet. Ask a question or hand over a task below.")
                        .font(DeskStyle.text).foregroundStyle(DeskStyle.quiet)
                        .multilineTextAlignment(.center).frame(maxWidth: 380)
                }
            }
            .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { reader in
                timeline(person, height: height, rows: rows, local: local, reader: reader)
                    .onChange(of: local.last?.id) { _, latest in
                        guard let latest else { return }
                        follow() // what he just wrote is at the end
                        Task { reader.scrollTo(latest, anchor: .bottom) }
                    }
                    // An older page went in above. Stay at the message he was reading.
                    .onChange(of: rows.first?.id) { old, _ in
                        let ids = rows.map(\.id)
                        guard let old, ids.dropFirst().contains(old) else { return }
                        window.added(above: old, in: ids)
                        Task { reader.scrollTo(old, anchor: .top) }
                    }
            }
        }
    }

    private func timeline(_ person: ChatEmployee, height: CGFloat, rows: [ChatMessage], local: [LocalBubble],
                          reader: ScrollViewProxy) -> some View {
        let ids = rows.map(\.id)
        let shown = window.range(in: ids)
        let atLatest = shown.upperBound == ids.count
        return ScrollView {
            // Not lazy. A lazy stack guesses the height of rows it hasn't built, and Desk 0.2.0 was
            // caught laying those rows out without end, at 18 GB. Every row shown is built instead,
            // and ChatWindow limits how many that is.
            VStack(alignment: .leading, spacing: 0) {
                if shown.lowerBound > 0 || chat.history?.older != nil {
                    Button("Show older messages") {
                        guard window.older(in: ids) else { return navigate(.moreHistory) }
                        let reading = ids[shown.lowerBound]
                        Task { reader.scrollTo(reading, anchor: .top) }
                    }
                        .buttonStyle(.link).font(DeskStyle.small).frame(maxWidth: .infinity)
                }
                if desk?.loadingHistory == true {
                    if desk?.chatError == nil {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Loading messages with \(person.name)…").foregroundStyle(DeskStyle.quiet)
                        }
                    } else {
                        Text("Couldn’t load messages with \(person.name). Trying again…")
                            .foregroundStyle(DeskStyle.quiet)
                    }
                }
                let latest = local.isEmpty ? rows.last(where: { $0.direction == .human })?.id : nil
                ForEach(shown.map { (index: $0, message: rows[$0]) }, id: \.message.id) { index, message in
                    let before = index == 0 ? nil : rows[index - 1]
                    ChatBubble(desk: desk, message: message, previous: before?.direction,
                               next: index + 1 < rows.count ? rows[index + 1].direction : nil,
                               name: person.name, newReply: chat.replyBadges.contains(message.id),
                               day: MessageClock().day(message.time, after: before?.time),
                               close: MessageClock().continues(message.time, after: before?.time),
                               latest: message.id == latest, person: person,
                               admin: admin,
                               viewportHeight: height, active: phase == .active,
                               observeReply: desk?.chatError == nil && (message.requiresDisplay ||
                                   desk?.watchesForReading(message) == true),
                               onViewed: { [target = desk?.destination] in
                                   guard let desk, let target, phase == .active else { return }
                                   desk.viewed(message.id, at: target, active: true, visible: true)
                                   if message.requiresDisplay {
                                       Task { await desk.display(message.id, at: target, active: true, visible: true) }
                                   }
                               })
                }
                if shown.upperBound < rows.count {
                    Button("Back to the latest messages") {
                        follow()
                        if let newest = ids.last { Task { reader.scrollTo(newest, anchor: .bottom) } }
                    }
                    .buttonStyle(.link).font(DeskStyle.small).frame(maxWidth: .infinity).padding(.top, 12)
                }
                ForEach(shown.upperBound == rows.count ? local : []) { row in
                    MessageRow(avatar: .you, name: "You", time: MessageClock().time(row.written)) {
                        if !row.text.isEmpty { MessageBody(text: row.text) }
                        if let file = row.filename {
                            Label(file, systemImage: "paperclip").font(DeskStyle.text).lineLimit(1)
                        }
                        if let desk, row.status == .stopped, let sent = desk.stopped(for: person.id) {
                            FailedSend(desk: desk, sent: sent)
                        } else if let label = row.label {
                            HStack(spacing: 4) {
                                if row.status == .waiting { Image(systemName: "clock") }
                                Text(label)
                            }.font(DeskStyle.small).foregroundStyle(DeskStyle.quiet)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .id("messages")
            .background(GeometryReader { content in
                let frame = content.frame(in: .named("timeline"))
                // Scrolls only after a new size, and scrolling changes no size, so this can't go round in circles.
                Color.clear.onChange(of: ChatPlace(top: frame.minY, height: frame.height, room: height)) { old, new in
                    if readingBack != person.id, atLatest, new.resized(from: old) { keepEnd(reader) }
                    if new.atEnd {
                        guard readingBack != nil else { return }
                        readingBack = nil
                        if atLatest { window.latest() }
                    } else if readingBack != person.id, settling == 0, new.leftEnd(from: old) {
                        readingBack = person.id
                        window.hold(in: ids)
                    }
                }
            })
        }
        .coordinateSpace(name: "timeline")
        // New messages pull the view down only while he is at the end.
        .defaultScrollAnchor(readingBack == person.id ? nil : .bottom)
        .id(person.id)
    }
}

/// Why a message didn't go, and what he can do about it, on the message itself.
struct FailedSend: View {
    let desk: DeskSession
    let sent: ChatSubmission

    var body: some View {
        if let problem = sent.problem {
            // Side by side when there's room. The choices never get cut off.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { reason(problem).fixedSize(); choices }
                VStack(alignment: .leading, spacing: 4) { reason(problem); choices }
            }
        }
    }

    private func reason(_ problem: String) -> some View {
        let calm = sent.state == .held
        return HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: calm ? "clock" : "exclamationmark.circle.fill")
            Text(problem)
        }
        .font(.system(size: 13, weight: calm ? .regular : .medium))
        .foregroundStyle(calm ? DeskStyle.quiet : DeskStyle.bad)
    }

    private var choices: some View {
        HStack(spacing: 12) {
            if sent.canRetry {
                Button(sent.state == .held ? "Send" : "Try again") { Task { await desk.retrySubmission(sent.id) } }
            }
            if desk.canEdit(sent) {
                Button("Edit") { desk.editChat(sent.id) }
            }
            Button(sent.state == .unconfirmed ? "Hide" : "Delete") { desk.dismissChat(sent.id) }
                .help(sent.state == .unconfirmed
                      ? "Removes it from this screen only. If it arrived, it stays with \(desk.recipient(of: sent))." : "")
        }
        .buttonStyle(.link).font(.system(size: 13, weight: .medium)).fixedSize()
    }
}

/// Messages that weren't sent, while the chat itself can't be shown.
struct UnsentList: View {
    let desk: DeskSession

    var body: some View {
        ForEach(desk.unsent) { sent in
            VStack(alignment: .leading, spacing: 4) {
                Text("To \(desk.recipient(of: sent))").font(DeskStyle.name)
                if let file = sent.file { Label(file.name, systemImage: "paperclip").lineLimit(1) }
                Text(sent.text).font(DeskStyle.text).textSelection(.enabled).lineLimit(3)
                FailedSend(desk: desk, sent: sent)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.top, 8)
        }
    }
}

/// What this person needs from the owner, above the chat and away from the message box.
/// One at a time; a long request scrolls inside the card, and its buttons stay in view.
private struct QuestionShelf: View {
    let desk: DeskSession
    let person: ChatEmployee
    let maximum: CGFloat
    @State private var shown: QuestionPin.ID?
    @State private var requestHeight: CGFloat = 0

    var body: some View {
        let pins = desk.pins(for: person.id)
        if desk.pinsUnavailable {
            note("Can’t check whether \(person.name) needs you right now")
        } else if let warning = desk.inbox?.shelfNote(for: person.id, name: person.name) {
            note(warning)
        }
        if let notice = desk.notice(for: person.id) {
            Label(notice.text(person.name), systemImage: notice.sent ? "checkmark" : "info.circle")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(notice.sent ? DeskStyle.good : DeskStyle.quiet)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.top, 12)
        }
        if !pins.isEmpty, desk.editor == nil {
            // The open one stays open when another is answered or arrives.
            let index = pins.firstIndex { $0.id == shown } ?? 0
            card(pins, index)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(DeskStyle.small).foregroundStyle(DeskStyle.quiet)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.top, 8)
    }

    private func card(_ pins: [QuestionPin], _ index: Int) -> some View {
        let item = pins[index].item
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label("Needs you", systemImage: "hand.raised.fill")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(DeskStyle.amberText)
                Spacer(minLength: 0)
                if let asked = item?.timestamp, let time = MessageClock().asked(asked) {
                    Text("Asked \(time)").help(MessageClock().full(asked) ?? "")
                }
                if pins.count > 1 {
                    step("chevron.left", "Previous request", to: index - 1, pins)
                    Text("\(index + 1) of \(pins.count)").monospacedDigit()
                    step("chevron.right", "Next request", to: index + 1, pins)
                }
            }
            .font(DeskStyle.small).foregroundStyle(DeskStyle.quiet)
            if let item {
                request(item)
                if item.canAnswer {
                    Button("Review question") { Task { await desk.openPin(item) } }
                        .buttonStyle(.borderedProminent)
                        .disabled(desk.busy || desk.recovery != nil)
                } else if item.canReply {
                    CardAnswer(desk: desk, pin: pins[index], item: item).id(pins[index].id)
                } else if item.canApprove, let request = item.request {
                    CardApproval(desk: desk, pin: pins[index], request: request).id(pins[index].id)
                } else {
                    Text(item.needsApproval
                         ? Reply.approvalElsewhere
                         : "Reply in the message box below. This stays here until \(person.name) closes it.")
                        .font(DeskStyle.small).foregroundStyle(DeskStyle.quiet)
                }
            } else {
                Text("This request can’t be read right now. Desk keeps trying.").font(DeskStyle.text)
            }
        }
        .padding(12)
        .background(DeskStyle.amberBack, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(DeskStyle.amber) }
        .padding(.horizontal, 16).padding(.top, 12)
        .accessibilityElement(children: .contain)
    }

    private func request(_ item: Item) -> some View {
        let body = VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: item.heading).font(DeskStyle.title)
            if let rest = item.details { Text(verbatim: rest).font(DeskStyle.text).lineSpacing(3) }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        // As tall as the request, up to a limit. Past that it scrolls.
        return ScrollView {
            body.background {
                GeometryReader { text in
                    Color.clear.onChange(of: text.size.height, initial: true) { _, height in requestHeight = height }
                }
            }
        }
        .frame(height: min(max(requestHeight, 20), max(60, maximum * 0.4)))
    }

    private func step(_ symbol: String, _ label: String, to index: Int, _ pins: [QuestionPin]) -> some View {
        Button { shown = pins[index].id } label: { Image(systemName: symbol) }
            .buttonStyle(.plain).disabled(!pins.indices.contains(index))
            .help(label).accessibilityLabel(label)
    }
}

/// Approve or decline what an employee asks to do. Approving asks for Touch ID or the Mac password.
struct CardApproval: View {
    let desk: DeskSession
    let pin: QuestionPin
    let request: ApprovalRequest

    var body: some View {
        let step = desk.approvalStep(for: pin)
        if case .failed(let reason)? = step { problem(reason) }
        if step == .unconfirmed { problem("Not sure this arrived. Trying again can’t count twice.") }
        HStack(spacing: 8) {
            if step == .unconfirmed {
                Button("Try again") { Task { await desk.retryDecision(pin) } }.buttonStyle(.borderedProminent)
            } else {
                Button("Approve") { Task { await desk.decide(pin, approve: true) } }
                    .buttonStyle(.borderedProminent).disabled(!desk.canDecide(pin))
                Button("Decline") { Task { await desk.decide(pin, approve: false) } }
                    .buttonStyle(.bordered).disabled(!desk.canDecide(pin))
            }
            if step == .checking || step == .sending { ProgressView().controlSize(.small) }
        }
        Text("Approve asks for Touch ID or your Mac password, and allows this once."
             + (MessageClock().asked(request.answer_by).map { " Open until \($0)." } ?? ""))
            .font(DeskStyle.small).foregroundStyle(DeskStyle.quiet)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func problem(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.circle.fill")
            .font(.system(size: 13, weight: .medium)).foregroundStyle(DeskStyle.bad)
    }
}

/// The answer to one request, on its card. Either button closes the request.
private struct CardAnswer: View {
    let desk: DeskSession
    let pin: QuestionPin
    let item: Item

    var body: some View {
        let reply = desk.reply(to: pin), locked = reply?.state == .sending || reply?.state == .unconfirmed
        TextField(item.asksToDo ? "Add a note (optional), or write a reply" : "Write a reply",
                  text: Binding(get: { desk.replyDraft(for: pin) }, set: { desk.editReply($0, for: pin) }),
                  axis: .vertical)
            .textFieldStyle(.plain).font(DeskStyle.text).lineLimit(1...4)
            .padding(8)
            .background(DeskStyle.box, in: RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(DeskStyle.line) }
            .disabled(locked)
        if let problem = reply?.problem {
            Label(problem, systemImage: "exclamationmark.circle.fill")
                .font(.system(size: 13, weight: .medium)).foregroundStyle(DeskStyle.bad)
        }
        HStack(spacing: 8) {
            if reply?.state == .unconfirmed {
                Button("Try again") { Task { await desk.retryReply(pin) } }.buttonStyle(.borderedProminent)
            } else {
                if item.asksToDo {
                    send("Done", done: true).buttonStyle(.borderedProminent)
                    send("Send reply", done: false).buttonStyle(.bordered)
                } else {
                    send("Send reply", done: false).buttonStyle(.borderedProminent)
                }
            }
            if reply?.state == .sending { ProgressView().controlSize(.small) }
        }
        // Its own line, so a narrow window wraps the words and never the buttons.
        Text((item.asksToDo ? "Either one closes this." : "This closes the request.")
             + " To ask something first, use the message box below.")
            .font(DeskStyle.small).foregroundStyle(DeskStyle.quiet)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func send(_ title: String, done: Bool) -> some View {
        Button(title) { Task { await desk.sendReply(pin, done: done) } }
            .disabled(!desk.canSendReply(pin, done: done))
    }
}
