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
    var unsent = Set<String>()
    let navigate: (ChatRead) -> Void

    @State private var query = ""
    @State private var chosen: String?
    @FocusState private var searching: Bool

    private func choose(_ id: String) {
        if !query.isEmpty { chosen = id }
        query = ""
        searching = false
        if id != selected { navigate(.employee(id)) }
    }

    var body: some View {
        let preference = sample ? $sampleOrder : $saved
        let order = DMOrder(people, saved: preference.wrappedValue)
        let directory = EmployeeDirectory(order.people, query: query, more: more, unread: unread)
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(DeskStyle.quiet)
                TextField("Find someone", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searching)
                    .onSubmit { if let id = directory.jump { choose(id) } }
                    .onExitCommand { query = ""; searching = false }
                Button("⌘K") { searching = true }
                    .buttonStyle(.plain).foregroundStyle(DeskStyle.quiet)
                    .keyboardShortcut("k", modifiers: .command)
                    .help("Find someone by name")
                    .accessibilityLabel("Find someone")
            }
            .font(.system(size: 13))
            .padding(.horizontal, 8).frame(height: 30)
            .background(DeskStyle.box, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(DeskStyle.line) }
            .padding(.horizontal, 12).padding(.top, 44).padding(.bottom, 4) // Below the window's buttons.
            ScrollViewReader { list in
                List(selection: Binding(get: { selected }, set: { if let id = $0 { choose(id) } })) {
                    ForEach(directory.rows) { row in
                        person(row).tag(row.id).moveDisabled(!query.isEmpty)
                    }
                    .onMove { offsets, destination in
                        preference.wrappedValue = order.moving(offsets, to: destination)
                    }
                    if let statusAge {
                        Text(statusAge).font(DeskStyle.small).foregroundStyle(DeskStyle.quiet)
                    }
                    if directory.rows.isEmpty {
                        Text(more ? "No matches loaded" : "No matches · Try a shorter name.")
                            .foregroundStyle(DeskStyle.quiet)
                    }
                    if more {
                        Button("Show more people") { navigate(.moreEmployees) }
                    }
                }.listStyle(.sidebar).scrollContentBackground(.hidden)
                .onChange(of: people.map(\.id), initial: true) {
                    if preference.wrappedValue != order.data { preference.wrappedValue = order.data }
                }
                .onChange(of: query) {
                    // Rows that come back push the list down, even past its end. So say where it should be, and again
                    // once they are drawn: until then their heights are guesses.
                    let wanted = query.isEmpty ? chosen ?? selected : nil
                    // The open chat can be with someone who isn't loaded, and scrolling to them would do nothing.
                    if let id = (directory.rows.first { $0.id == wanted } ?? directory.rows.first)?.id {
                        list.scrollTo(id, anchor: .center)
                        Task { list.scrollTo(id, anchor: .center) }
                    }
                    chosen = nil
                }
            }
        }
        .frame(width: 220)
        .background(DeskStyle.side, ignoresSafeAreaEdges: [])
    }

    private func person(_ row: EmployeeDirectory.Row) -> some View {
        let light = self.light(row.person), waiting = pins(row.id)
        return HStack(spacing: 10) {
            Avatar(row.person, size: 28)
                .overlay(alignment: .bottomTrailing) {
                    if light.state != .needs {
                        StatusMark(state: light.state).opacity(light.old ? 0.45 : 1)
                            .padding(2).background(DeskStyle.side, in: Circle())
                            .offset(x: 5, y: 5)
                    }
                }
            VStack(alignment: .leading, spacing: 0) {
                Text(row.person.name).font(.system(size: 14, weight: row.unread ? .bold : .regular)).lineLimit(1)
                if let detail = row.detail {
                    Text(detail).font(DeskStyle.small).foregroundStyle(DeskStyle.quiet).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            if unsent.contains(row.id) {
                Pill(text: "Not sent", back: DeskStyle.bad, front: DeskStyle.page)
            } else if waiting > 0 {
                Pill.needsYou(waiting)
            }
            if row.unread {
                Circle().fill(Color.accentColor).frame(width: 9, height: 9)
                    .accessibilityLabel("Unread replies").help("Unread replies")
            }
        }
        .frame(minHeight: 36)
        .help([light.label, row.fullID].compactMap { $0 }.joined(separator: "\n"))
        .accessibilityElement(children: .combine)
        .accessibilityValue(light.label)
    }
}
