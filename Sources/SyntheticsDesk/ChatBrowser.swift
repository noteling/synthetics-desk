import DeskCore
import SwiftUI

struct ChatBrowser: View {
    let chat: Conversations
    let desk: DeskSession?
    let navigate: (ChatRead) -> Void
    let admin: () -> Void


    private var navigationLocked: Bool { desk?.busy == true || desk?.editor != nil }

    var body: some View {
        GeometryReader { geometry in
            browser(maximum: geometry.size.height * 0.5)
        }
    }

    private func browser(maximum: CGFloat) -> some View {
        HStack(spacing: 0) {
            List(selection: Binding(get: { chat.employee?.id }, set: { id in
                if let id, id != chat.employee?.id { navigate(.employee(id)) }
            })) {
                Section("Employees") {
                    ForEach(chat.employees.rows) { person in
                        HStack {
                            Label(person.name, systemImage: "person.crop.circle")
                            if desk?.chatError == nil, let activity = person.typing(at: .now) {
                                Circle().fill(.green).frame(width: 7, height: 7)
                                    .accessibilityLabel(activity).help(activity)
                            }
                        }
                            .badge(desk?.pins(for: person.id).count ?? 0).tag(person.id)
                    }
                    if chat.employees.older != nil {
                        Button("More employees") { navigate(.moreEmployees) }
                    }
                }
            }
            .disabled(navigationLocked).listStyle(.sidebar).frame(width: 200)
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
                    if let sent = desk.outgoing {
                        SubmissionView(desk: desk, sent: sent)
                    }
                    if let target = desk.destination {
                        HStack {
                            Composer(text: Binding(
                                get: { desk.draft(at: target) },
                                set: { desk.edit($0, at: target) }
                            ), maximum: maximum) { Task { await desk.compose(target) } }
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
                            .help("Return sends · Shift-Return adds a line · ⌘B bold · ⌘I italic")
                            Button("Send") {
                                guard (NSApp.keyWindow?.firstResponder as? DraftView)?.hasMarkedText() != true else { return }
                                Task { await desk.compose(target) }
                            }
                                .buttonStyle(.borderedProminent)
                                .disabled(!desk.canCompose || !ChatSubmission.allowed(desk.draft(at: target)))
                        }.padding().id(target)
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
                Text(person.name).font(.headline)
                Text(person.route == .configured ? "Route configured" : "Route unavailable")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }.padding()
    }

    private func transcript(_ person: ChatEmployee) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if chat.history?.older != nil {
                    Button("Show older") { navigate(.moreHistory) }
                }
                if chat.timeline.isEmpty {
                    Text("No messages yet")
                        .foregroundStyle(.secondary)
                }
                ForEach(chat.timeline) { message in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(message.direction == .human ? "You" : person.name).font(.headline)
                            if chat.replyBadges.contains(message.id) {
                                Text("New reply").font(.caption).foregroundStyle(.secondary)
                                    .padding(.horizontal, 6).background(.quaternary, in: Capsule())
                            }
                        }
                        MessageBody(text: message.text)
                        Text("\(message.channel) · \(message.time) · \(message.receipt.rawValue)")
                            .font(.caption).foregroundStyle(.secondary)
                        switch message.kind {
                        case .question:
                            Button("Check Admin → Needs you") { admin() }
                        case .approval: Text("Approval · Use the web desk.")
                        case .attachment: Text("Media unavailable")
                        case .message: EmptyView()
                        }
                    }
                }
            }.padding()
        }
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
        case .rejected: "Request rejected. Copy your text before dismissing."
        case .accepted: "Stored · waiting for history"
        case .unconfirmed: "Send unconfirmed · dismissing loses retry, not the message"
        }
    }

    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                Text("To \(sent.employee) · \(status)").font(.caption)
                Text(sent.text).textSelection(.enabled).lineLimit(3)
            }
            Spacer()
            if desk.queuedCount > 0 {
                Text("\(desk.queuedCount) queued").font(.caption)
            }
            if sent.state == .held {
                Button("Send queued") { Task { await desk.retrySubmission(sent.id) } }
            }
            if sent.state == .unconfirmed {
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
        }
        if !pins.isEmpty || desk.editor != nil {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Needs you", systemImage: "pin.fill").font(.headline)
                    if let editor = desk.editor {
                        LiveAnswer(desk: desk, editor: editor, suggestion: false)
                            .id(editor.id).disabled(desk.busy)
                    } else {
                        ForEach(pins) { pin in
                            HStack {
                                if let item = pin.item {
                                    VStack(alignment: .leading) {
                                        Text(item.title).textSelection(.enabled)
                                        if let project = item.ref.project {
                                            Text(project).font(.caption)
                                        }
                                    }
                                    Spacer()
                                    Button("Review question") { Task { await desk.openPin(item) } }
                                        .buttonStyle(.borderedProminent)
                                        .disabled(desk.busy || desk.recovery != nil)
                                } else {
                                    Text("Question unavailable · Status unknown")
                                }
                            }
                        }
                        Text("Chat messages don’t answer these questions.").font(.caption)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            .frame(height: desk.editor == nil ? 108 : 166)
            .background(.orange.opacity(0.13))
            Divider()
        }
    }
}
