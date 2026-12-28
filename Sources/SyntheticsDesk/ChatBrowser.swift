import DeskCore
import SwiftUI

struct ChatBrowser: View {
    @Environment(\.scenePhase) private var phase
    let chat: Conversations
    let desk: DeskSession?
    let navigate: (ChatRead) -> Void
    let admin: () -> Void


    private var navigationLocked: Bool { desk?.busy == true || desk?.editor != nil }
    private var selectionLocked: Bool { desk?.canNavigate == false }

    var body: some View {
        GeometryReader { geometry in
            browser(maximum: geometry.size.height * 0.5)
        }
    }

    private func browser(maximum: CGFloat) -> some View {
        HStack(spacing: 0) {
            // Age even if both network tasks are suspended.
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                EmployeeSidebar(people: chat.employees.rows, sample: desk == nil, selected: chat.employee?.id,
                                more: chat.employees.older != nil,
                                light: { desk?.light(for: $0) ?? SidebarLights(nil).light(for: $0, at: .now) },
                                statusAge: desk?.statusAge(),
                                unread: desk?.unread ?? [], pins: { desk?.pins(for: $0).count ?? 0 }, navigate: navigate)
            }
            .disabled(selectionLocked)
            Divider()
            VStack(spacing: 0) {
                if let person = chat.employee {
                    header(person).disabled(navigationLocked)
                    Divider()
                    if let desk {
                        QuestionShelf(desk: desk, employee: person.id)
                    }
                    transcript(person).disabled(navigationLocked)
                    if desk?.chatError == nil, let activity = person.typing(at: .now) {
                        Text(activity).font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal).padding(.bottom, 6)
                    }
                } else {
                    ContentUnavailableView("No employees enabled", systemImage: "person.2")
                }
                Divider()
                if let desk {
                    if let sent = desk.outgoing, sent.state != .pending || sent.employee != chat.employee?.id {
                        SubmissionView(desk: desk, sent: sent)
                    }
                    if desk.editor == nil, let target = desk.destination {
                        AttachmentComposer(desk: desk, target: target, maximum: maximum)
                            .id(target)
                    }
                } else {
                    HStack {
                        TextField("Read-only sample", text: .constant(""), axis: .vertical)
                            .textFieldStyle(.roundedBorder)
                        Button("Send") {}.buttonStyle(.borderedProminent)
                    }.disabled(true).padding()
                }
            }
        }
    }

    private func header(_ person: ChatEmployee) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(person.name).font(.title3.weight(.semibold))
                Text(person.route == .configured ? "Route configured" : "Route unavailable")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }.padding(.horizontal, 16).padding(.vertical, 8)
    }

    private func transcript(_ person: ChatEmployee) -> some View {
        GeometryReader { viewport in
            messages(person, height: viewport.size.height)
        }
    }

    private func messages(_ person: ChatEmployee, height: CGFloat) -> some View {
        let local = desk?.localBubbles(for: person.id) ?? []
        return ScrollViewReader { reader in
            timeline(person, height: height, local: local)
                .onChange(of: local.last?.id) { _, latest in
                    if let latest { reader.scrollTo(latest, anchor: .bottom) }
                }
        }
    }

    private func timeline(_ person: ChatEmployee, height: CGFloat, local: [LocalBubble]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if chat.history?.older != nil {
                    Button("Show older") { navigate(.moreHistory) }
                }
                if desk?.loadingHistory == true {
                    if desk?.chatError == nil {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Loading messages with \(person.name)…").foregroundStyle(.secondary)
                        }
                    } else {
                        Text("Couldn’t load messages with \(person.name). Trying again…").foregroundStyle(.secondary)
                    }
                } else if chat.timeline.isEmpty && local.isEmpty {
                    Text(desk == nil ? "No messages in this sample" : "No messages yet · Write below to start the conversation.")
                        .foregroundStyle(.secondary)
                }
                let rows = chat.timeline
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, message in
                    ChatBubble(desk: desk, message: message, previous: index == 0 ? nil : rows[index - 1].direction,
                               next: index + 1 < rows.count ? rows[index + 1].direction : nil,
                               name: person.name, newReply: chat.replyBadges.contains(message.id),
                               day: MessageClock().day(message.time, after: index == 0 ? nil : rows[index - 1].time),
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
                ForEach(local) { row in
                    VStack(alignment: .trailing, spacing: 4) {
                        VStack(alignment: .leading) {
                            if !row.text.isEmpty { MessageBody(text: row.text) }
                            if let file = row.filename { Label(file, systemImage: "paperclip").lineLimit(1) }
                        }
                        .messageSurface(outgoing: true)
                        Text(row.status).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.leading, 36)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }.padding(16)
        }
        .coordinateSpace(name: "timeline")
        .defaultScrollAnchor(.bottom)
        .id(person.id)
    }
}

struct SubmissionView: View {
    let desk: DeskSession
    let sent: ChatSubmission

    private var status: String {
        switch sent.state {
        case .held: "Queue paused · not sent"
        case .pending: "Sending…"
        case .notSent: "Not sent. Copy your text before dismissing."
        case .rejected(507): "Storage full · attachment not sent"
        case .rejected: sent.uploadRefusal ?? "Request rejected. Copy your text before dismissing."
        case .accepted: "Stored · waiting for history"
        case .unconfirmed: "Send unconfirmed · dismissing loses retry, not the message"
        }
    }

    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                Text("To \(desk.recipient(of: sent)) · \(status)").font(.caption)
                if let file = sent.file { Label(file.name, systemImage: "paperclip").lineLimit(1) }
                Text(sent.text).textSelection(.enabled).lineLimit(3)
            }
            Spacer()
            if desk.queuedCount > 0 {
                Text("\(desk.queuedCount) queued").font(.caption)
            }
            if sent.state == .held {
                Button("Send queued") { Task { await desk.retrySubmission(sent.id) } }
            }
            if sent.state == .unconfirmed || (sent.state == .notSent && sent.file != nil) {
                Button("Retry identical message") { Task { await desk.retrySubmission(sent.id) } }
            }
            if sent.state != .pending && !desk.busy {
                Button("Dismiss") { desk.dismissChat(sent.id) }
            }
        }.padding()
    }
}

private struct QuestionShelf: View {
    let desk: DeskSession
    let employee: String

    var body: some View {
        let pins = desk.pins(for: employee)
        if desk.pinsUnavailable {
            Text("Inbox unavailable · Questions may be out of date").font(.caption)
        } else if let warning = desk.inbox?.shelfWarning(for: employee) {
            Label(warning, systemImage: "exclamationmark.triangle").font(.caption)
        }
        if !pins.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Label {
                        Text("Needs you").font(.headline)
                    } icon: {
                        Image(systemName: "pin.fill").foregroundStyle(Color.accentColor)
                    }
                    if desk.editor != nil {
                        Text("Reviewing question…")
                    } else {
                        ForEach(pins) { pin in
                            HStack {
                                if let item = pin.item {
                                    VStack(alignment: .leading) {
                                        QuestionText(item: item)
                                        if let project = item.ref.project {
                                            Text(project).font(.caption)
                                        }
                                    }
                                    Spacer()
                                    if item.canAnswer {
                                        Button("Review question") { Task { await desk.openPin(item) } }
                                            .buttonStyle(.borderedProminent)
                                            .disabled(desk.busy || desk.recovery != nil)
                                    }
                                } else {
                                    Text("Question unavailable · Status unknown")
                                }
                            }
                        }
                        if pins.contains(where: { $0.item?.canAnswer == true }) {
                            Text("To answer, choose Review question rather than sending a chat message.").font(.caption)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 8)
            }
            .frame(height: 108)
            .background(Color(nsColor: .controlBackgroundColor))
            Divider()
        }
    }
}
