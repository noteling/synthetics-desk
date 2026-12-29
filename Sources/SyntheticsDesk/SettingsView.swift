import DeskCore
import SwiftUI

/// The deployment's own files, one per employee. What a tab means is the deployment's business, not Desk's.
struct SettingsView: View {
    let desk: DeskSession
    @State private var next: SettingsBoard.Place?

    private var board: SettingsBoard { desk.settings }

    var body: some View {
        VStack(spacing: 0) {
            if board.tabs.isEmpty {
                ContentUnavailableView("Settings unavailable", systemImage: "gearshape",
                                       description: Text(board.error ?? "This Desk service has no settings tabs."))
            } else if board.homes.isEmpty {
                ContentUnavailableView("No employees here", systemImage: "person")
            } else {
                pickers
                Divider()
                content
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DeskStyle.page)
        .task(id: board.tabs) {
            if board.place == nil, let tab = board.tabs.first, let home = board.homes.first {
                await desk.openSettings(.init(tab: tab.id, home: home.home))
            }
        }
        .confirmationDialog("Discard your changes?", isPresented: Binding(get: { next != nil }, set: { if !$0 { next = nil } }),
                            presenting: next) { place in
            Button("Discard changes", role: .destructive) { open(place) }
            Button("Keep editing", role: .cancel) {}
        } message: { _ in Text("They haven’t been saved.") }
    }

    private var pickers: some View {
        HStack(spacing: 16) {
            Picker("Setting", selection: choice(\.tab) { .init(tab: $0, home: board.place?.home ?? "") }) {
                ForEach(board.tabs) { Text($0.name).tag($0.id) }
            }.fixedSize()
            Picker("Employee", selection: choice(\.home) { .init(tab: board.place?.tab ?? "", home: $0) }) {
                ForEach(board.homes) { row in
                    // Two people may share a name; the folder tells them apart.
                    let twin = board.homes.filter { $0.employee == row.employee }.count > 1
                    Text(twin ? "\(row.employee) (\(row.home))" : row.employee).tag(row.home)
                }
            }.fixedSize()
            Spacer(minLength: 0)
        }
        .disabled(board.busy)
        .padding(.horizontal, 20).padding(.vertical, 12)
    }

    private func choice(_ part: @escaping (SettingsBoard.Place) -> String,
                        _ place: @escaping (String) -> SettingsBoard.Place) -> Binding<String> {
        Binding(get: { board.place.map(part) ?? "" }, set: { new in
            let target = place(new)
            guard target != board.place else { return }
            if board.changed { next = target } else { open(target) }
        })
    }

    private func open(_ place: SettingsBoard.Place) { Task { await desk.openSettings(place) } }

    @ViewBuilder private var content: some View {
        if let root = board.root {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    SettingEditor(node: Binding(get: { desk.settings.root ?? root }, set: { desk.settings.root = $0 }),
                                  label: nil)
                    if let file = board.file {
                        Text(file).font(DeskStyle.small).foregroundStyle(DeskStyle.quiet).textSelection(.enabled)
                    }
                }
                .frame(maxWidth: 680, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
                .disabled(board.busy)
            }
            Divider()
            footer
        } else if let trouble = board.trouble {
            ContentUnavailableView {
                Label("Can’t show this file", systemImage: "doc")
            } description: {
                if board.mustReload, let notice = board.notice { Text(notice.text) }
                Text(trouble).textSelection(.enabled)
            } actions: { again }.fillsPage()
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if board.busy {
                ProgressView().controlSize(.small)
                Text("Saving…").foregroundStyle(DeskStyle.quiet)
            } else if let notice = board.notice {
                SettingNotice(notice: notice)
                if case .reload = notice { again }
            }
            Spacer(minLength: 0)
            Button("Undo changes") { desk.undoSettings() }.disabled(!board.changed || board.busy || board.mustReload)
            Button("Save") { Task { await desk.saveSettings() } }
                .buttonStyle(.borderedProminent).keyboardShortcut("s", modifiers: .command)
                .disabled(!board.changed || board.busy || board.mustReload)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
    }

    @ViewBuilder private var again: some View {
        if let place = board.place { Button("Load again") { open(place) }.disabled(board.busy) }
    }
}

struct SettingNotice: View {
    let notice: SettingsBoard.Notice

    var body: some View {
        if case .saved = notice {
            Label(notice.text, systemImage: "checkmark.circle").foregroundStyle(DeskStyle.good)
        } else {
            Label(notice.text, systemImage: "exclamationmark.triangle").foregroundStyle(DeskStyle.bad)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }
}

/// One value of the file, with everything inside it.
struct SettingEditor: View {
    @Binding var node: SettingNode
    let label: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch node.type {
            case .object:
                heading
                VStack(alignment: .leading, spacing: 14) { fields }
                    .padding(.leading, label == nil ? 0 : 12)
            case .array:
                heading
                rows
            case .boolean:
                Toggle(isOn: $node.on) {
                    Text(label ?? "On")
                    if !node.isSet { Text("Not set") }
                }.disabled(node.readOnly)
                help
            case .string, .number:
                if let label { Text(label).font(DeskStyle.small).foregroundStyle(DeskStyle.quiet) }
                entry
                help
            }
        }
    }

    @ViewBuilder private var heading: some View {
        if let label { Text(label).font(DeskStyle.name) }
        help
    }

    @ViewBuilder private var help: some View {
        if let text = node.help {
            Text(text).font(DeskStyle.small).foregroundStyle(DeskStyle.quiet).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var entry: some View {
        if node.readOnly {
            Text(node.isSet ? node.value : "Not set").textSelection(.enabled)
                .foregroundStyle(node.isSet ? .primary : .secondary)
        } else if node.choices.isEmpty {
            TextField(node.isSet ? "" : "Not set", text: $node.value, axis: .vertical)
                .lineLimit(1...8).textFieldStyle(.roundedBorder).labelsHidden()
                .accessibilityLabel(label ?? "Value")
        } else {
            Picker(label ?? "Value", selection: Binding(get: { node.isSet ? node.value : "" },
                                                        set: { if !$0.isEmpty { node.value = $0 } })) {
                if !node.isSet { Text("Not set").tag("") }
                // The file may hold something the list doesn't. Showing another choice instead would be a lie.
                if node.isSet, !node.choices.contains(node.value) { Text(node.value).tag(node.value) }
                ForEach(node.choices, id: \.self) { Text($0).tag($0) }
            }.labelsHidden().fixedSize()
        }
    }

    private var fields: some View {
        ForEach(node.fields) { field in SettingEditor(node: child(field), label: field.label) }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 8) {
            if node.items.isEmpty { Text("Nothing here yet").foregroundStyle(DeskStyle.quiet) }
            ForEach(node.items) { row in
                HStack(alignment: .top, spacing: 12) {
                    SettingRow(node: item(row))
                    Spacer(minLength: 0)
                    if !node.readOnly {
                        Button { node.remove(row.id) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).help("Remove").accessibilityLabel("Remove")
                    }
                }
                .padding(10)
                .background(DeskStyle.box, in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(DeskStyle.line) }
            }
            if node.canAdd { Button("Add", systemImage: "plus") { node.add() } }
        }
        .disabled(node.readOnly)
    }

    // By identity, not position: a field that is still ending its edit must not write into the row that took its place.
    private func child(_ field: SettingNode.Field) -> Binding<SettingNode> {
        Binding(get: { node.fields.first { $0.id == field.id }?.node ?? field.node }, set: { new in
            if let index = node.fields.firstIndex(where: { $0.id == field.id }) { node.fields[index].node = new }
        })
    }

    private func item(_ row: SettingNode) -> Binding<SettingNode> {
        Binding(get: { node.items.first { $0.id == row.id } ?? row }, set: { new in
            if let index = node.items.firstIndex(where: { $0.id == row.id }) { node.items[index] = new }
        })
    }
}

/// A list row. A few plain fields sit side by side, as in "site, access".
struct SettingRow: View {
    @Binding var node: SettingNode

    var body: some View {
        let short = node.type == .object && node.fields.count <= 3
            && node.fields.allSatisfy { $0.node.type != .object && $0.node.type != .array }
        if short {
            HStack(alignment: .top, spacing: 12) {
                ForEach(node.fields) { field in
                    SettingEditor(node: Binding(get: { node.fields.first { $0.id == field.id }?.node ?? field.node },
                                                set: { new in
                        if let index = node.fields.firstIndex(where: { $0.id == field.id }) { node.fields[index].node = new }
                    }), label: field.label)
                }
            }
        } else {
            SettingEditor(node: $node, label: nil)
        }
    }
}
