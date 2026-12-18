import SwiftUI
import DeskCore

@main
struct DeskApp: App {
    private let sample = try? Sample.load()

    var body: some Scene {
        Window("Synthetics Desk", id: "desk") {
            if let sample {
                InboxView(sample: sample)
                    .frame(minWidth: 520, minHeight: 480)
            } else {
                ContentUnavailableView("Couldn’t load the sample inbox", systemImage: "tray")
            }
        }
        .defaultSize(width: 680, height: 760)
    }
}

private struct InboxView: View {
    let sample: Sample

    var body: some View {
        VStack(spacing: 0) {
            Label("Sample inbox · Replies stay in this window", systemImage: "wifi.slash")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding()
            Divider()
            List {
                Section("Needs you") {
                    ForEach(sample.inbox.needs_you) { item in
                        Entry(item: item) {
                            if item.ref.id == sample.question.question_id {
                                Text(sample.question.body)
                                AnswerField(question: sample.question)
                            } else {
                                Text(item.title)
                            }
                        }
                    }
                }
                Section("Worth noticing") {
                    ForEach(sample.inbox.worth_noticing) { item in
                        Entry(item: item) { Text(item.title) }
                    }
                }
                Section("Blockers") {
                    ForEach(sample.inbox.blockers) { item in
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
                    ForEach(sample.inbox.you_could) { item in
                        Entry(item: item) {
                            Text(item.title)
                            SuggestionButtons()
                        }
                    }
                }
            }
            .listStyle(.inset)
        }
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
