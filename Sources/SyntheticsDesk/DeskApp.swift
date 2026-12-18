import SwiftUI
import DeskCore

@main
struct DeskApp: App {
    var body: some Scene {
        Window("Synthetics Desk", id: "desk") {
            DeskView().frame(minWidth: 520, minHeight: 480)
        }
        .defaultSize(width: 680, height: 760)
    }
}

private struct DeskView: View {
    @State private var desk = DeskSession()
    @State private var code = ""
    @State private var sample: Sample?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if sample != nil {
                    Label("Sample · Replies stay here", systemImage: "wifi.slash")
                    Spacer()
                    Button("Close sample") { sample = nil }
                } else if desk.paired {
                    Label("Local inbox · Read only", systemImage: "tray")
                    Spacer()
                    Button("Refresh") { Task { await desk.refresh() } }
                    Button("Disconnect") { desk.disconnect() }
                } else {
                    SecureField("One-time pairing code", text: $code)
                        .textFieldStyle(.roundedBorder)
                    Button("Pair") {
                        let submitted = code
                        code = ""
                        Task { await desk.pair(submitted) }
                    }
                    .disabled(code.isEmpty)
                    .keyboardShortcut(.defaultAction)
                    Button("Try sample") {
                        code = ""
                        sample = try? Sample.load()
                    }
                }
                if desk.busy { ProgressView().controlSize(.small) }
            }
            .disabled(desk.busy)
            .padding()
            Divider()
            if let message = desk.message, sample == nil {
                Text(message).foregroundStyle(.secondary).padding()
            }
            if let inbox = sample?.inbox ?? desk.inbox {
                InboxView(inbox: inbox, sample: sample)
                    .id(sample != nil)
            } else if desk.paired || desk.busy {
                Spacer()
            } else {
                ContentUnavailableView("Connect to your local desk",
                    systemImage: "lock",
                    description: Text("Use a code from answer-desk pair on this Mac, or try the offline sample."))
            }
        }
    }
}

private struct InboxView: View {
    let inbox: Inbox
    let sample: Sample?

    var body: some View {
        List {
            Section("Needs you") {
                ForEach(inbox.needs_you) { item in
                    Entry(item: item) {
                        if let sample, item.ref.id == sample.question.question_id {
                            Text(sample.question.body)
                            AnswerField(question: sample.question)
                        } else {
                            Text(item.title)
                        }
                    }
                }
            }
            Section("Worth noticing") {
                ForEach(inbox.worth_noticing) { item in
                    Entry(item: item) { Text(item.title) }
                }
            }
            Section("Blockers") {
                ForEach(inbox.blockers) { item in
                    Entry(item: item) {
                        Text(item.title)
                        if let reason = item.waiting_for, !reason.isEmpty {
                            Text(reason)
                        }
                        let people = (item.on_whom ?? []).joined(separator: ", ")
                        Text("Waiting on: \(people.isEmpty ? "Unknown" : people) · Since: \(item.waitStart)")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section("You could") {
                ForEach(inbox.you_could) { item in
                    Entry(item: item) {
                        Text(item.title)
                        if sample != nil { SuggestionButtons() }
                    }
                }
            }
        }
        .listStyle(.inset)
    }
}

private struct Entry<Content: View>: View {
    let item: Item
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(item.employee).fontWeight(.semibold)
                if let project = item.ref.project {
                    Text(project).foregroundStyle(.secondary)
                }
            }
            content()
        }
        .padding(.vertical, 6)
    }
}

private struct AnswerField: View {
    let question: Question
    @State private var text = ""
    @State private var saved = false

    var body: some View {
        if saved {
            Label(text, systemImage: "checkmark.circle")
            Button("Edit sample reply") { saved = false }
        } else {
            HStack {
                TextField("Your answer", text: $text, axis: .vertical)
                    .lineLimit(1...5)
                Button("Save sample reply") { saved = true }
                    .buttonStyle(.borderedProminent)
                    .disabled((try? question.submission(answer: text)) == nil)
            }
        }
    }
}

private struct SuggestionButtons: View {
    @State private var answer: String?

    var body: some View {
        HStack {
            Button("Yes") { answer = "yes" }
            Button("No") { answer = "no" }
            if let answer {
                Text("Sample reply: \(answer)").foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.bordered)
    }
}
