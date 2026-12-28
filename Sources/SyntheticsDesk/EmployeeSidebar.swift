import DeskCore
import SwiftUI

struct EmployeeSidebar: View {
    let people: [ChatEmployee]
    let sample: Bool
    @AppStorage("directMessageOrder.v1") private var saved = Data()
    @State private var sampleOrder = Data()
    let selected: String?
    let more: Bool
    let light: (ChatEmployee) -> EmployeeLight
    let statusAge: String?
    let unread: Set<String>
    let pins: (String) -> Int
    let navigate: (ChatRead) -> Void

    @State private var showKey = false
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
            }.padding(.horizontal, 16).padding(.vertical, 8)
            List(selection: Binding(get: { selected }, set: { if let id = $0 { choose(id) } })) {
                Section {
                    ForEach(directory.rows) { row in
                        HStack {
                            let light = light(row.person)
                            StatusLight(state: light.state).opacity(light.old ? 0.45 : 1)
                                .accessibilityLabel(light.label)
                                .help(light.label)
                            VStack(alignment: .leading) {
                                Text(row.person.name).fontWeight(row.unread ? .bold : .regular)
                                if let detail = row.detail {
                                    Text(detail).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if row.unread {
                                Circle().fill(Color.accentColor).frame(width: 9, height: 9)
                                    .accessibilityLabel("Unread replies").help("Unread replies")
                            }
                        }.padding(.vertical, 4).badge(pins(row.id)).tag(row.id)
                        .moveDisabled(!query.isEmpty)
                    }
                    .onMove { offsets, destination in
                        preference.wrappedValue = order.moving(offsets, to: destination)
                    }
                    if let statusAge {
                        Text(statusAge).font(.caption).foregroundStyle(.secondary)
                    }
                    if directory.rows.isEmpty {
                        Text(more ? "No matches loaded" : "No matches · Try a shorter name.")
                            .foregroundStyle(.secondary)
                    }
                    if more {
                        Button("More employees") { navigate(.moreEmployees) }
                    }
                } header: {
                    HStack {
                        Text("Direct messages").font(.subheadline.weight(.semibold))
                        Button { showKey.toggle() } label: {
                            Image(systemName: "questionmark.circle")
                        }
                        .buttonStyle(.plain)
                        .help("Employee status key")
                        .accessibilityLabel("Employee status key")
                        .popover(isPresented: $showKey) {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(EmployeeLight.State.legend, id: \.self) { state in
                                    HStack {
                                        StatusLight(state: state).accessibilityHidden(true)
                                        Text(state.rawValue)
                                    }
                                }
                                Text("Faded  Not updated for a minute or more").font(.caption)
                                Text("?  Status unavailable").font(.caption)
                            }.font(.body).foregroundStyle(.primary).padding(16)
                        }
                    }
                }
            }.listStyle(.sidebar)
            .onChange(of: people.map(\.id), initial: true) {
                if preference.wrappedValue != order.data { preference.wrappedValue = order.data }
            }
        }.frame(width: 220)
    }
}

private struct StatusLight: View {
    let state: EmployeeLight.State

    private var mark: (symbol: String, color: Color) {
        switch state {
        case .needs: ("exclamationmark.circle.fill", .red)
        case .off: ("minus.circle.fill", .gray)
        case .impaired: ("exclamationmark.triangle.fill", .orange)
        case .busy: ("clock.fill", .yellow)
        case .free: ("checkmark.circle.fill", .green)
        case .checking: ("ellipsis", .secondary)
        case .unavailable: ("questionmark", .secondary)
        }
    }

    var body: some View {
        Image(systemName: mark.symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(mark.color)
            .frame(width: 16)
    }
}
