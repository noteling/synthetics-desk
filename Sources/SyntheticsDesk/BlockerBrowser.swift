import DeskCore
import SwiftUI

struct BlockerBrowser: View {
    @Environment(\.dismiss) private var dismiss
    @State private var filter = BlockerSnapshot.Filter.all
    private let snapshot = try? BlockerSnapshot.sample()

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("Blockers · Separate read-only sample").font(.headline)
                Spacer()
                Button("Done") { dismiss() }
            }
            if let snapshot {
                if let time = snapshot.as_of {
                    Text("Snapshot: \(time)").foregroundStyle(.secondary)
                }
                WaitFilter(snapshot: snapshot, filter: $filter)
                let rows = snapshot.rows(filter)
                if rows.isEmpty {
                    ContentUnavailableView("No matching waits", systemImage: "hourglass")
                } else {
                    List(rows) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title).font(.headline)
                            Text([item.employee, item.ref.project].compactMap { $0 }.joined(separator: " · "))
                            if let reason = item.waiting_for { Text(reason) }
                            let people = (item.on_whom ?? []).joined(separator: ", ")
                            Text("Waiting on: \(people.isEmpty ? "Unknown" : people)")
                            Text("Since: \(item.waitStart)").foregroundStyle(.secondary)
                            if let wake = item.wake_at { Text("Scheduled wake: \(wake)") }
                        }.padding(.vertical, 6)
                    }
                }
            } else {
                ContentUnavailableView("Sample unavailable", systemImage: "exclamationmark.triangle")
            }
        }.padding().frame(width: 500, height: 500)
    }
}

struct WaitFilter: View {
    let snapshot: BlockerSnapshot
    @Binding var filter: BlockerSnapshot.Filter

    var body: some View {
        Picker("Show", selection: $filter) {
            Text("All waits").tag(BlockerSnapshot.Filter.all)
            Text("Scheduled wake").tag(BlockerSnapshot.Filter.scheduled)
            Text("No listed recipient").tag(BlockerSnapshot.Filter.unassigned)
            ForEach(snapshot.people, id: \.self) { person in
                Text("Waiting on \(person)").tag(BlockerSnapshot.Filter.person(person))
            }
        }
    }
}
