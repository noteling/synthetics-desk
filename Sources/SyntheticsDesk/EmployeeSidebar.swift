import DeskCore
import SwiftUI

struct EmployeeSidebar: View {
    private enum Choice: Hashable { case dm(String), group(GroupRoute) }
    let desk: DeskSession?
    let people: [ChatEmployee]
    let sample: Bool
    @AppStorage("directMessageOrder.v1") private var saved = Data()
    @State private var sampleOrder = Data()
    let selected: String?
    let more, fresh: Bool
    let unread: Set<String>
    let pins: (String) -> Int
    let navigate: (ChatRead) -> Void

    @State private var query = ""
    @FocusState private var searching: Bool

    private func choose(_ id: String) {
        query = ""
        searching = false
        if id != selected { navigate(.employee(id)) }
    }

    var body: some View {
        let preference = sample ? $sampleOrder : $saved
        let order = DMOrder(people, saved: preference.wrappedValue)
        let directory = EmployeeDirectory(order.people, query: query, more: more, unread: unread)
        VStack(spacing: 0) {
            HStack {
                TextField("Find employee", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .focused($searching)
                    .onSubmit { if let id = directory.jump { choose(id) } }
                    .onExitCommand { query = ""; searching = false }
                Button("⌘K") { searching = true }
                    .keyboardShortcut("k", modifiers: .command)
                    .help("Find employee by name")
                    .accessibilityLabel("Find employee")
            }.padding(10)
            let choice = desk?.panel.route.map(Choice.group) ?? selected.map(Choice.dm)
            List(selection: Binding(get: { choice }, set: { item in
                switch item {
                case .dm(let id): choose(id)
                case .group(let route):
                    query = ""
                    searching = false
                    desk?.showGroup(route)
                case nil: break
                }
            })) {
                if let desk, desk.panel.enabled {
                    Section("Groups") {
                        Label("New group", systemImage: "plus").tag(Choice.group(.create))
                        ForEach(desk.panel.groups) { group in
                            Label { Text(group.name) } icon: { Image(systemName: "person.3") }
                                .tag(Choice.group(.thread(group.id)))
                        }
                    }
                }
                Section("Direct messages") {
                    ForEach(directory.rows) { row in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(row.person.name).fontWeight(row.unread ? .bold : .regular)
                                if let detail = row.detail {
                                    Text(detail).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if fresh, let activity = row.person.typing(at: .now) {
                                Circle().fill(.green).frame(width: 7, height: 7)
                                    .accessibilityLabel(activity).help(activity)
                            }
                            if row.unread {
                                Circle().fill(.blue).frame(width: 9, height: 9)
                                    .accessibilityLabel("Unread replies").help("Unread replies")
                            }
                        }.badge(pins(row.id)).tag(Choice.dm(row.id))
                        .moveDisabled(!query.isEmpty)
                    }
                    .onMove { offsets, destination in
                        preference.wrappedValue = order.moving(offsets, to: destination)
                    }
                    if directory.rows.isEmpty {
                        Text(more ? "No matches loaded" : "No matches").foregroundStyle(.secondary)
                    }
                    if more {
                        Button("More employees") { navigate(.moreEmployees) }
                    }
                }
            }.listStyle(.sidebar)
            .onChange(of: people.map(\.id), initial: true) {
                if preference.wrappedValue != order.data { preference.wrappedValue = order.data }
            }
        }.frame(width: 220)
    }
}
