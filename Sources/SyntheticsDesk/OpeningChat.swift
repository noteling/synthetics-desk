import DeskCore
import SwiftUI

/// Until the desk answers: the names from the last launch, if there are any, and what Desk is waiting for.
struct OpeningChat: View {
    let desk: DeskSession

    var body: some View {
        HStack(spacing: 0) {
            if !desk.savedPeople.isEmpty {
                SavedPeople(people: desk.savedPeople)
                Divider()
            }
            ContentUnavailableView {
                Label(desk.unreachable ? "Waiting for your desk on this Mac…"
                          : desk.chatError?.description ?? "Opening chat…", systemImage: "bubble.left")
            } description: {
                Text(desk.unreachable
                     ? "You’re still connected. Chat opens when the desk service answers; you won’t need a new code."
                     : "Choose Refresh to reload chat or Admin to check your inbox.")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Names only. No search, selection or dragging, so neither a click nor a key can open someone
/// the desk hasn't confirmed. His own order is read here, never written.
private struct SavedPeople: View {
    let people: [SavedPerson]
    @AppStorage("directMessageOrder.v1") private var order = Data()

    var body: some View {
        let checking = EmployeeLight.State.checking
        List {
            ForEach(DMOrder(people, saved: order).people) { person in
                HStack(spacing: 10) {
                    Avatar(id: person.id, name: person.name, size: 28)
                        .overlay(alignment: .bottomTrailing) {
                            StatusMark(state: checking).padding(2)
                                .background(DeskStyle.side, in: Circle()).offset(x: 5, y: 5)
                        }
                    Text(person.name).font(.system(size: 14)).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .frame(height: 36)
                .help(checking.rawValue)
                .accessibilityElement(children: .combine)
                .accessibilityValue(checking.rawValue)
            }
            Text(checking.rawValue).font(DeskStyle.small).foregroundStyle(DeskStyle.quiet)
        }
        .listStyle(.sidebar).scrollContentBackground(.hidden)
        .padding(.top, 27) // The names stay where they are when the real list and its search field arrive.
        .frame(width: 220)
        .background(DeskStyle.side, ignoresSafeAreaEdges: [])
    }
}
