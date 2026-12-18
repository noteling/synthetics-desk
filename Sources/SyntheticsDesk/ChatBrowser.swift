import DeskCore
import SwiftUI

struct ChatBrowser: View {
    @Binding var chat: Conversations
    @State private var error: String?

    var body: some View {
        HStack(spacing: 0) {
            List(selection: Binding(get: { chat.employee?.id }, set: { id in
                if let id, id != chat.employee?.id { update { try chat.selectEmployee(id) } }
            })) {
                Section("Employees") {
                    ForEach(chat.employees.rows) { person in
                        Label(person.name, systemImage: "person.crop.circle").tag(person.id)
                    }
                    if chat.employees.older != nil {
                        Button("More employees") { update { try chat.moreEmployees() } }
                    }
                }
            }
            .listStyle(.sidebar).frame(width: 200)
            Divider()
            VStack(spacing: 0) {
                if let person = chat.employee {
                    header(person)
                    Divider()
                    transcript(person)
                } else {
                    ContentUnavailableView("No employees enabled", systemImage: "person.2")
                }
                if let error { Text(error).foregroundStyle(.secondary) }
                Divider()
                HStack {
                    TextField("Read-only sample", text: .constant(""), axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                    Button("Send") {}.buttonStyle(.borderedProminent)
                }.disabled(true).padding()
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
                        update { try chat.selectThread(thread.id) }
                    }
                }
                if chat.threads?.older != nil {
                    Button("More threads") { update { try chat.moreThreads() } }
                }
            }.frame(maxWidth: 270)
            Button("New") { update { try chat.selectThread(nil) } }
        }.padding()
    }

    private func transcript(_ person: ChatEmployee) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if chat.history?.older != nil {
                    Button("Show older") { update { try chat.moreHistory() } }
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
                            Button("Check Admin → Needs you") { chat.section = .admin }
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

    private func update(_ action: () throws -> Void) {
        do { try action(); error = nil }
        catch { self.error = (error as? ChatError ?? .invalid).description }
    }
}
