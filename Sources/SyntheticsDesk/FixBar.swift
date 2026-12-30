import DeskCore
import SwiftUI

/// Under the person's name: what is wrong, and a button that fixes it after a confirmation.
struct FixBar: View {
    let desk: DeskSession
    let person: ChatEmployee

    private var plan: FixPlan? {
        if case .ready(_, let plan)? = desk.fixStep(for: person.id) { return plan }
        return nil
    }

    var body: some View {
        let step = desk.fixStep(for: person.id), fixes = desk.fixes(for: person.id), hint = desk.hint(for: person)
        if step != nil || !fixes.isEmpty || hint != nil {
            VStack(alignment: .leading, spacing: 8) {
                if let step { HStack(spacing: 8) { progress(step) } } else { offers(fixes, hint) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .font(.system(size: 13)).controlSize(.small)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(DeskStyle.amberBack)
            .alert(plan?.title ?? "", isPresented: Binding(get: { plan != nil }, set: { _ in }), presenting: plan) { plan in
                Button(plan.confirm) { desk.startFix(for: person.id) }
                Button("Cancel", role: .cancel) { desk.cancelFix(for: person.id) }
            } message: { Text($0.text) }
        }
    }

    @ViewBuilder private func progress(_ step: FixStep) -> some View {
        switch step {
        case .said(let text):
            Text(text).fixedSize(horizontal: false, vertical: true)
        case .unconfirmed:
            Text("Not sure this went through. Trying again can’t do it twice.")
                .fixedSize(horizontal: false, vertical: true)
            Button("Try again") { desk.startFix(for: person.id) }
        case .asking, .ready, .running:
            ProgressView()
            if case .running(let fix, _) = step { Text(fix.doing) }
        }
    }

    /// One line for each, so a second button can't squeeze the first one's words.
    @ViewBuilder private func offers(_ fixes: [Fix], _ hint: String?) -> some View {
        if let hint { Text(hint).fixedSize(horizontal: false, vertical: true) }
        ForEach(fixes) { fix in
            HStack(spacing: 8) {
                Text(fix.text).fixedSize(horizontal: false, vertical: true)
                Button(fix.label) { Task { await desk.askFix(fix, for: person.id) } }.fixedSize()
            }
        }
    }
}
