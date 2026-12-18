import DeskCore
import SwiftUI

struct ChatBrowser: View {
    let sample: ChatSample

    var body: some View {
        NavigationStack {
            BrowserList(sample: sample, load: sample.employees, empty: "No employees enabled") { employee in
                NavigationLink {
                    threads(employee)
                } label: {
                    VStack(alignment: .leading) {
                        Text(employee.name).font(.headline)
                        Text(employee.route == .configured ? "Route configured" : "Route unavailable")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Direct conversations")
        }
    }

    private func threads(_ employee: ChatEmployee) -> some View {
        BrowserList(sample: sample, load: { try sample.threads(employee.id) },
                    empty: "No direct conversations") { thread in
            NavigationLink {
                history(employee, thread)
            } label: {
                VStack(alignment: .leading) {
                    Text(thread.title).font(.headline)
                    Text("\(thread.channel) · \(thread.latest)").foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(employee.name)
    }

    private func history(_ employee: ChatEmployee, _ thread: ChatThread) -> some View {
        BrowserList(sample: sample, load: { try sample.history(employee.id, thread.id) },
                    empty: "No messages") { message in
            VStack(alignment: .leading, spacing: 5) {
                Text(message.direction == .human ? "You" : employee.name).font(.headline)
                Text(message.text).textSelection(.enabled)
                Text("\(message.channel) · \(message.time) · \(message.receipt.rawValue)")
                    .font(.caption).foregroundStyle(.secondary)
                switch message.kind {
                case .question: Text("Question · Check Needs you for open questions.")
                case .approval: Text("Approval · Use the web desk.")
                case .attachment: Text("Media unavailable")
                case .message: EmptyView()
                }
            }
            .padding(.vertical, 5)
        }
        .navigationTitle("\(employee.name) · \(thread.title)")
    }
}

private struct BrowserList<Row: Identifiable & Decodable, Content: View>: View where Row.ID == String {
    let sample: ChatSample
    let load: () throws -> ChatPage<Row>
    let empty: String
    @ViewBuilder let content: (Row) -> Content
    @State private var page: ChatPage<Row>?
    @State private var error: String?

    var body: some View {
        List {
            if let page {
                if page.rows.isEmpty { Text(empty).foregroundStyle(.secondary) }
                ForEach(page.rows, content: content)
                if page.older != nil {
                    Button("Show older") {
                        do { try self.page?.more(using: sample.read) }
                        catch { show(error) }
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.secondary) }
        }
        .onAppear {
            guard page == nil else { return }
            do { page = try load() }
            catch { show(error) }
        }
    }

    private func show(_ failure: Error) {
        error = (failure as? ChatError ?? .invalid).description
    }
}
