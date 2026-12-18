import DeskCore
import SwiftUI

struct TagBrowser: View {
    @Environment(\.dismiss) private var dismiss
    private let feed = try? TaggedFeed.load()

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("Sample tags · Read only").font(.headline)
                Spacer()
                Button("Done") { dismiss() }
            }
            if let feed {
                List {
                    Section("Worth noticing") { rows(feed.notices) }
                    Section("You could") { rows(feed.suggestions) }
                }
                Text("Yes and no are replies to questions, never approvals.")
                    .foregroundStyle(.secondary)
            } else {
                Text("Sample unavailable.")
            }
        }
        .padding()
        .frame(width: 460, height: 360)
    }

    private func rows(_ entries: [TaggedFeed.Entry]) -> some View {
        ForEach(entries) { entry in
            if let title = entry.title {
                VStack(alignment: .leading) {
                    Text(verbatim: title)
                    Text("\(entry.author) · \(entry.origin)").foregroundStyle(.secondary)
                }
            }
        }
    }
}
