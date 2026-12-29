import DeskCore
import SwiftUI

/// What Set Up will do, and the click that lets it. Nothing changes before that click.
struct SetupSheet: View {
    let setup: SetupFlow
    /// Messages that a new login would lose.
    let unsent: Int
    let apply: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.system(size: 17, weight: .semibold))
            content
            HStack { buttons }
        }
        .font(DeskStyle.text)
        .frame(width: 540, alignment: .leading)
        .padding(20)
        .interactiveDismissDisabled(setup.busy)
    }

    private var title: String {
        switch setup.step {
        case .which?: "Which Synthetics should Desk use?"
        case .owner?: "Who are you?"
        case .stopped?: "Setup stopped"
        case .waiting?: "Desk is set up"
        case .plan(let plan, _)? where !plan.changes && !plan.signs_out: "Desk is already set up"
        default: "Set up Desk"
        }
    }

    @ViewBuilder private var content: some View {
        switch setup.step {
        case .looking?, nil: busy("Looking for your employees…")
        case .which(let found)?:
            Text("Your employees run on more than one. The first is used by most of them.")
            choices(found) { one in
                Task { await setup.choose(one) }
            } label: { one in
                Text(one.root).lineLimit(1).truncationMode(.middle)
                Text(one.homes.joined(separator: ", ")).font(DeskStyle.small).foregroundStyle(DeskStyle.quiet).lineLimit(2)
                Text("Python: " + one.python).font(DeskStyle.small).foregroundStyle(DeskStyle.quiet)
                    .lineLimit(1).truncationMode(.middle)
                Text("Synthetics: " + one.package).font(DeskStyle.small).foregroundStyle(DeskStyle.quiet)
                    .lineLimit(1).truncationMode(.middle)
            }
        case .owner(let owners)?:
            Text("These employees have different owners. Choose yourself; Desk then shows only yours.")
            choices(owners.map(Owner.init)) { owner in
                Task { await setup.choose(owner: owner.id) }
            } label: { Text($0.id) }
        case .plan(let plan, let note)?:
            SetupPlanView(plan: plan, note: note, unsent: unsent) { on in Task { await setup.allowApprovals(on) } }
        case .working?: busy("Setting up. This can take a minute or two…")
        case .stopped(let text)?: Text(text).fixedSize(horizontal: false, vertical: true)
        case .waiting(let names)?:
            Text("Not in Desk until they have started once: \(names.joined(separator: ", ")). They then show up by themselves.")
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var buttons: some View {
        Spacer()
        switch setup.step {
        case .waiting?: Button("Done") { setup.close() }.keyboardShortcut(.defaultAction)
        case .working?: EmptyView()
        case .plan(let plan, _)?:
            cancel
            // Not the default button: Return must not agree to something nobody has read.
            Button(plan.changes ? "Set Up" : "Restart Service", action: apply)
        case .stopped?:
            cancel
            Button("Check Again") { Task { await setup.open() } }.keyboardShortcut(.defaultAction)
        default: cancel
        }
    }

    private var cancel: some View { Button("Cancel", role: .cancel) { setup.close() }.keyboardShortcut(.cancelAction) }

    private func busy(_ text: String) -> some View {
        HStack(spacing: 8) { ProgressView().controlSize(.small); Text(text) }
    }

    private struct Owner: Identifiable { let id: String }

    private func choices<One: Identifiable, Label: View>(_ all: [One], pick: @escaping (One) -> Void,
                                                         @ViewBuilder label: @escaping (One) -> Label) -> some View {
        ScrollView {
            VStack(spacing: 8) {
                ForEach(all) { one in
                    Button { pick(one) } label: {
                        VStack(alignment: .leading, spacing: 2) { label(one) }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(6)
                    }
                }
            }
        }.frame(height: min(CGFloat(all.count) * 96, 300))
    }
}

/// On its own so that a test can measure it with a long list.
struct SetupPlanView: View {
    let plan: SetupPlan
    let note: String?
    let unsent: Int
    let allowApprovals: (Bool) -> Void

    var body: some View {
        ViewThatFits(in: .vertical) {
            details
            VStack(alignment: .leading, spacing: 6) {
                ScrollView { details }
                Label("Scroll to see everything", systemImage: "arrow.down")
                    .font(DeskStyle.small).foregroundStyle(DeskStyle.quiet)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        // Without approvals a line appears below; the sheet keeps its height.
        .frame(height: !plan.first ? 200 : plan.approvals ? 308 : 278, alignment: .top)
        Divider()
        // Outside the list, so a long one can't hide it.
        Toggle("Approve or decline employees’ requests in Desk",
               isOn: Binding(get: { plan.approvals }, set: allowApprovals))
        if !plan.approvals {
            Text("Off: approve in another app instead, or the request expires.")
                .font(DeskStyle.small).foregroundStyle(DeskStyle.quiet).fixedSize(horizontal: false, vertical: true)
        }
        if plan.signs_out || (plan.changes && !plan.first) {
            Text(ending).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let note { Text(note) }
            if !plan.changes {
                Text(plan.signs_out ? "The settings are saved, but setup didn’t finish. Restart Desk’s service to finish it."
                     : "Nothing needs to change. If Desk can’t connect, restart its service. That doesn’t end your login.")
            }
            if plan.first { // What he agrees to, before a list that can be long.
                list("Desk will be able to:", plan.can)
                Text("Setup adds a settings file to each employee’s folder and starts a background service at login. Only this Mac can reach it. macOS may show “Background Items Added” for it.")
                    .font(DeskStyle.small).foregroundStyle(DeskStyle.quiet)
            }
            HStack(alignment: .top, spacing: 24) {
                part("Owner", [plan.human])
                part("Employees in " + plan.root, plan.employees.map { $0.name + (!plan.first && $0.new ? " (new)" : "") })
            }
            if !plan.no_longer.isEmpty { part("No longer in Desk", plan.no_longer) }
            if !plan.left_out.isEmpty { part("Left out", plan.left_out.map { $0.folder + ": " + $0.why }) }
            if plan.changes, !plan.first { list("Desk can then:", plan.can) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var ending: String {
        guard plan.signs_out else { return "Desk connects when setup is done." }
        return "This ends your current Desk login everywhere. Desk connects again when setup is done."
            + (unsent > 0 ? " Messages that weren’t sent will be lost." : "")
    }

    private func part(_ title: String, _ names: [String]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(DeskStyle.small).foregroundStyle(DeskStyle.quiet)
            Text(names.joined(separator: ", "))
        }
    }

    private func list(_ title: String, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(DeskStyle.small).foregroundStyle(DeskStyle.quiet)
            ForEach(Array(lines.enumerated()), id: \.offset) { Text("• " + $0.element) }
        }
    }
}
