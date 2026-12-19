import DeskCore
import SwiftUI

struct ChatBrowser: View {
    let chat: Conversations
    let desk: DeskSession?
    let navigate: (ChatRead) -> Void
    let admin: () -> Void


    var body: some View {
        HStack(spacing: 0) {
            List(selection: Binding(get: { chat.employee?.id }, set: { id in
                if let id, id != chat.employee?.id { navigate(.employee(id)) }
            })) {
                Section("Employees") {
                    ForEach(chat.employees.rows) { person in
                        Label(person.name, systemImage: "person.crop.circle").tag(person.id)
                    }
                    if chat.employees.older != nil {
                        Button("More employees") { navigate(.moreEmployees) }
                    }
                }
            }
            .disabled(desk?.busy == true).listStyle(.sidebar).frame(width: 200)
            Divider()
            VStack(spacing: 0) {
                if let person = chat.employee {
                    header(person).disabled(desk?.busy == true)
                    Divider()
                    transcript(person).disabled(desk?.busy == true)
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
                            TextField("Message " + (chat.employee?.name ?? ""), text: Binding(
                                get: { desk.draft(at: target) },
                                set: { desk.edit($0, at: target) }
                            ), axis: .vertical)
                            .lineLimit(1...5).textFieldStyle(.roundedBorder)
                            .onSubmit { Task { await desk.compose(target) } }
                            Button("Send") { Task { await desk.compose(target) } }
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
            Menu(chat.thread?.title ?? "New conversation") {
                ForEach(chat.threads?.rows ?? []) { thread in
                    Button("\(thread.title) · \(thread.channel) · \(thread.latest)") {
                        navigate(.thread(thread.id))
                    }
                }
                if chat.threads?.older != nil {
                    Button("More threads") { navigate(.moreThreads) }
                }
            }.frame(maxWidth: 270)
            Button("New") { navigate(.thread(nil)) }
        }.padding()
    }

    private func transcript(_ person: ChatEmployee) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if chat.history?.older != nil {
                    Button("Show older") { navigate(.moreHistory) }
                }
                if chat.timeline.isEmpty {
                    Text(chat.thread == nil ? "New conversation" : "No messages")
                        .foregroundStyle(.secondary)
                }
                ForEach(chat.timeline) { message in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(message.direction == .human ? "You" : person.name).font(.headline)
                        Text(message.text).textSelection(.enabled)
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
        .id([person.id, chat.thread?.id ?? ""])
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
                Text("To \(sent.employee) · \(sent.thread ?? "new conversation") · \(status)").font(.caption)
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
