import DeskCore
import SwiftUI

struct GroupView: View {
    let desk: DeskSession
    let route: GroupRoute
    let people: [ChatEmployee]
    let more: Bool

    private var labels: [String: String] {
        DeskGroup.labels(Dictionary(uniqueKeysWithValues: people.map { ($0.id, $0.name) }))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Owner only · Only this group’s transcript is routed. Employees keep their normal memory and tools. This isn’t isolation.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if desk.panel.problem {
                Text("Couldn’t refresh groups. Retrying…").foregroundStyle(.orange)
            }
            if let write = desk.groupWrite { receipt(write) }
            if !desk.panel.enabled {
                ContentUnavailableView("Groups unavailable", systemImage: "person.3")
            } else if route == .create {
                Text("New group").font(.title2)
                Text("Choose at least two employees. Membership can’t be changed.")
                if !Set(people.map(\.id)).isSuperset(of: desk.panel.draft.people) {
                    Button("Clear unavailable selections") {
                        var draft = desk.panel.draft
                        draft.people.formIntersection(people.map(\.id))
                        desk.editGroup(draft, at: route, pairing: desk.pairing)
                    }
                }
                composer(nil)
                ScrollView {
                    VStack(alignment: .leading) {
                        let labels = self.labels
                        ForEach(people) { person in
                            Toggle(labels[person.id] ?? "Member", isOn: member(person.id))
                        }
                        if more {
                            Button("More employees") { Task { await desk.chatRead(.moreEmployees) } }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if let group = desk.panel.selected {
                Text(group.name).font(.title2)
                transcript(group)
                Text("All members receive messages. Delivered means stored, not read. Select mentions below; typing @ doesn’t mention anyone.")
                    .font(.caption).foregroundStyle(.secondary)
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(group.members, id: \.self) { id in
                            Toggle("@" + group.label(id), isOn: member(id)).toggleStyle(.button)
                        }
                    }
                }
                composer(group)
            } else {
                ContentUnavailableView("Group unavailable", systemImage: "person.3")
            }
        }.padding().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func member(_ id: String) -> Binding<Bool> {
        let scope = desk.pairing
        return Binding(get: { desk.panel.draft.people.contains(id) }, set: { selected in
            var draft = desk.panel.draft
            if selected { draft.people.insert(id) } else { draft.people.remove(id) }
            desk.editGroup(draft, at: route, pairing: scope)
        })
    }

    private func composer(_ group: DeskGroup?) -> some View {
        let scope = desk.pairing
        let draft = desk.panel.draft
        let text = Binding(get: { desk.panel.draft.text }, set: { value in
            var next = desk.panel.draft
            next.text = value
            desk.editGroup(next, at: route, pairing: scope)
        })
        let valid = group == nil
            ? draft.text.utf8.count <= 80 && draft.people.count >= 2 && Set(people.map(\.id)).isSuperset(of: draft.people)
            : desk.panel.loaded
        return HStack {
            TextField(group == nil ? "Name (80 bytes max)" : "Group message", text: text, axis: .vertical)
                .lineLimit(1...4).textFieldStyle(.roundedBorder)
            Button(group == nil ? "Create" : "Send") {
                Task {
                    await desk.submitDraft(draft, at: route, pairing: scope)
                    await desk.pollGroups()
                }
            }.buttonStyle(.borderedProminent)
                .disabled(!valid || !ChatSubmission.allowed(draft.text) || desk.groupWrite != nil)
        }
    }

    private func transcript(_ group: DeskGroup) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if desk.panel.messages.isEmpty {
                    Text(desk.panel.loaded ? "No messages yet" : "Loading…")
                }
                ForEach(desk.panel.messages.reversed()) { row in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(group.label(row.author)).bold()
                            Text(row.time).font(.caption).foregroundStyle(.secondary)
                        }
                        if !row.mentions.isEmpty {
                            Text(row.mentions.map { "@" + group.label($0) }.joined(separator: " · "))
                                .foregroundStyle(.blue)
                        }
                        Text(row.text).textSelection(.enabled)
                        Text(row.delivery.map { item in
                            group.label(item.employee) + ": " + item.state.rawValue
                                + (item.turn.map { " / " + $0.rawValue } ?? "")
                        }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                    }
                    Divider()
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.defaultScrollAnchor(.bottom)
    }

    @ViewBuilder private func receipt(_ write: GroupWrite) -> some View {
        let original = write.groupID.map(GroupRoute.thread) ?? .create
        HStack {
            if route != original {
                Button("View previous request") { desk.showGroup(original) }
            } else {
                VStack(alignment: .leading) {
                    Text(write.content).lineLimit(2)
                    if !write.employees.isEmpty {
                        let roster = labels
                        let names = write.employees.map { id in
                            desk.panel.selected?.label(id) ?? roster[id] ?? "Member"
                        }
                        Text((write.groupID == nil ? "Members: " : "Mentions: ") + names.joined(separator: ", "))
                            .font(.caption).lineLimit(2)
                    }
                    switch write.state {
                    case .pending: Text("Sending…")
                    case .notSent: Text("Not sent")
                    case .unconfirmed: Text("Unconfirmed. Dismissing and sending again could duplicate this.")
                    case .accepted: Text("Accepted")
                    case .rejected: Text("Request declined")
                    }
                }
                if write.state == .notSent || write.state == .unconfirmed {
                    Button("Retry original") { Task { await desk.retryGroup(write.id) } }
                        .disabled(!desk.panel.enabled || (write.groupID != nil && !desk.panel.loaded))
                }
                if case .accepted(let id) = write.state, write.groupID == nil,
                   desk.panel.groups.contains(where: { $0.id == id }) {
                    Button("Open group") {
                        desk.dismissGroupWrite(write.id)
                        desk.showGroup(.thread(id))
                    }
                }
                if write.state != .pending {
                    Button("Dismiss") { desk.dismissGroupWrite(write.id) }
                }
            }
        }
    }
}
