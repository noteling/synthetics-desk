import SwiftUI
import DeskCore

@main
enum DeskLauncher {
    @MainActor static func main() {
        guard CommandLine.arguments.dropFirst() == ["--check-bundle"] else {
            DeskApp.main()
            return
        }
        do {
            _ = try Sample.load()
            _ = try ChatSample.load()
            _ = try BlockerSnapshot.sample()
            _ = try TaggedFeed.load()
            print("Desk samples OK")
        } catch {
            print("Desk samples unavailable")
            exit(1)
        }
    }
}

struct DeskApp: App {
    var body: some Scene {
        Window(DeskView.development ? "Synthetics Desk · Development" : "Synthetics Desk", id: "desk") {
            DeskView().frame(minWidth: 720, minHeight: 480)
        }
        .defaultSize(width: 940, height: 760)
        .windowStyle(.hiddenTitleBar)
    }
}

private struct DeskView: View {
    // TEMPORARY, see Development. It never reads or saves the owner's connection.
    static let development = Development.isOn(CommandLine.arguments)
    private static let app = Bundle.main.bundleIdentifier ?? "org.noteling.SyntheticsDesk"
    @State private var person = Development.Person.david
    @State private var desk = DeskView.development ? DeskSession()
        : DeskSession(store: KeychainStore(),
                      connector: Connector(app: DeskView.app),
                      ownerCheck: TouchID.check)
    @State private var setup = DeskView.development ? nil : SetupFlow(app: DeskView.app)
    @State private var sample: Sample?
    @State private var chat: Conversations?
    @State private var section = DeskSection.chat
    @State private var sampleError: String?
    @State private var disconnecting = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(spacing: 0) {
            if Self.development { developmentStrip }
            // In a chat these controls share the line with the person's name.
            if !inChat {
                bar
                Divider()
            }
            if let message = desk.message, sample == nil {
                HStack { Text(message).foregroundStyle(.secondary) }.modifier(TopStrip())
            }
            if let draft = desk.recovery {
                HStack {
                    Text(draft.title)
                    ScrollView { Text(draft.answer).textSelection(.enabled) }.frame(height: 48)
                    Button("Dismiss draft") { desk.dismissRecovery() }
                }.modifier(TopStrip())
            }
            if let sample {
                if let chat, chat.section == .chat {
                    ChatBrowser(chat: chat, desk: nil, navigate: browseSample,
                                admin: { self.chat?.section = .admin }, controls: AnyView(sampleControls))
                    if let sampleError { Text(sampleError) }
                } else {
                    InboxView(inbox: sample.inbox, sample: sample, desk: desk)
                }
            } else if desk.paired && section == .chat {
                VStack(spacing: 0) {
                    if let model = desk.chat {
                        if desk.chatError != nil {
                            ChatTrouble()
                        }
                        ChatBrowser(chat: model, desk: desk, navigate: { action in
                            Task { await desk.chatRead(action) }
                        }, admin: { section = .admin }, controls: AnyView(controls))
                    } else {
                        UnsentList(desk: desk)
                        OpeningChat(desk: desk)
                    }
                }.task(id: phase == .active && !desk.openingPeople) {
                    guard phase == .active, !desk.openingPeople else { return }
                    while !Task.isCancelled {
                        await Task { await desk.pollPins() }.value
                        do { try await Task.sleep(for: .seconds(8)) } catch { return }
                    }
                }.task(id: phase) {
                    guard phase == .active else { return }
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(2)) } catch { return }
                        await Task { await desk.pollChat() }.value
                    }
                }.task(id: phase) {
                    guard phase == .active else { return }
                    while !Task.isCancelled {
                        // Stop scheduling on blur, but let an in-flight request
                        // finish: URL cancellation would look like a read failure.
                        let started = ContinuousClock.now
                        await Task { await desk.pollPeople() }.value
                        // Rest at least as long as the read took: a slow Mac needs fewer reads, not more.
                        let rest = max(.seconds(2), ContinuousClock.now - started)
                        do { try await Task.sleep(for: rest) } catch { return }
                    }
                }
            } else if desk.paired && section == .settings {
                SettingsView(desk: desk)
            } else if Self.development && !desk.paired {
                ContentUnavailableView("Choose who is connecting", systemImage: "hammer",
                                       description: Text("No code needed. Messages go only to Codex and Juniper as tests. Nothing you send here counts as an instruction or an approval."))
                    .fillsPage()
            } else if let title = desk.placeholder {
                Placeholder(desk: desk, title: title)
            } else if let inbox = desk.inbox {
                InboxView(inbox: inbox, sample: nil, desk: desk)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .confirmationDialog("Disconnect Desk?", isPresented: $disconnecting) {
            Button("Disconnect", role: .destructive) { desk.disconnect() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Desk stays disconnected until someone chooses Connect."
                 + (desk.unsentCount > 0 ? " Messages that weren’t sent will be lost." : ""))
        }
        .task { await desk.resume() }
        // Asked until the service answers once: Desk may have started before it.
        .task(id: desk.paired) {
            while desk.paired, !desk.settings.known, !Task.isCancelled {
                await Task { await desk.loadSettings() }.value
                if desk.settings.known { return }
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
            }
        }
        // A fresh presentation per editor, independent of the pin/list scroll
        // position. Only explicit editor actions may discard an uncertain retry.
        .sheet(item: .constant(desk.editor)) { editor in
            LiveAnswer(desk: desk, editor: editor, suggestion: editor.suggestion)
                .frame(width: 480)
                .padding(20)
                .disabled(desk.busy)
                .interactiveDismissDisabled()
        }
        .sheet(isPresented: Binding(get: { setup?.step != nil }, set: { if !$0 { setup?.close() } })) {
            if let setup { SetupSheet(setup: setup, unsent: desk.unsentCount, apply: runSetup) }
        }
        .onChange(of: desk.paired) { loginChanged() }
        .onChange(of: section) { _, selected in
            if selected == .admin, desk.paired, desk.inbox == nil {
                Task { await desk.refresh() }
            }
        }
    }

    /// The chat has its own top line, once there is a chat to show.
    private var inChat: Bool {
        sample != nil ? chat?.section == .chat : desk.paired && section == .chat && desk.chat != nil
    }

    // TEMPORARY, see Development. Above everything and in its own color, on every screen.
    private var developmentStrip: some View {
        Label(desk.paired ? "Development · Test only · Connected as \(person.name), not verified"
              : "Development · Test only", systemImage: "hammer.fill")
            .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
            .frame(maxWidth: .infinity).frame(height: 28)
            .background(DeskStyle.development)
    }

    private var sampleControls: some View {
        HStack(spacing: 12) {
            Label("Sample · Replies stay here", systemImage: "wifi.slash").font(DeskStyle.small)
                .foregroundStyle(DeskStyle.quiet).lineLimit(1)
            if chat != nil {
                sections(Binding(get: { chat?.section ?? .admin }, set: { chat?.section = $0 }), settings: false)
            }
            Button("Close sample") { sample = nil; chat = nil }
        }
    }

    private func sections(_ selected: Binding<DeskSection>, settings: Bool) -> some View {
        Picker("Section", selection: selected) {
            Text("Chat").tag(DeskSection.chat)
            Text("Admin").tag(DeskSection.admin)
            if settings { Text("Settings").tag(DeskSection.settings) }
        }.pickerStyle(.segmented).labelsHidden().frame(width: settings ? 200 : 130)
    }

    private var controls: some View {
        HStack(spacing: 12) {
            if desk.busy { ProgressView().controlSize(.small) }
            sections($section, settings: desk.settings.visible || section == .settings)
                .disabled(desk.busy || desk.editor != nil || (desk.chat == nil && desk.chatError == nil))
            Menu {
                Button("Refresh", action: reload).keyboardShortcut("r", modifiers: .command)
                    .disabled(desk.busy || desk.editor != nil)
                Divider()
                if let setup {
                    Button("Set Up Again…") { Task { await setup.open() } }.disabled(desk.busy || desk.editor != nil)
                }
                Button("Disconnect…") { disconnecting = true }.disabled(desk.busy || desk.editor != nil)
            } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 16))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Refresh, set up or disconnect").accessibilityLabel("More")
        }
    }

    // Only here is it known that a login is new.
    private func loginChanged() { if desk.paired { setup?.connected() } }

    /// The click on Set Up also connects: nobody has to choose Connect right after it.
    private func runSetup() {
        Task {
            guard let plan = await setup?.apply() else { return }
            if !desk.paired { section = .chat }
            await desk.connect(afterSetup: plan.signs_out)
        }
    }

    private func reload() {
        Task {
            if section == .chat {
                await desk.chatRead(.start)
                await desk.pollPins()
            } else if section == .admin { await desk.refresh() }
            await desk.loadSettings()
        }
    }

    private var bar: some View {
        HStack {
            if sample != nil {
                Spacer()
                sampleControls
            } else if desk.paired {
                Text(section == .admin ? "Admin" : section == .settings ? "Settings" : "Chat").font(DeskStyle.title)
                Spacer()
                controls
            } else if Self.development {
                Spacer()
                Picker("Who is connecting?", selection: $person) {
                    ForEach(Development.Person.allCases) { Text($0.name).tag($0) }
                }.fixedSize()
                Button("Connect") {
                    section = .chat
                    Task { await desk.openDevelopment(as: person) }
                }.keyboardShortcut(.defaultAction).disabled(desk.busy)
            } else {
                pairing.disabled(desk.busy)
                if desk.busy { ProgressView().controlSize(.small) }
            }
        }
        .modifier(TopStrip()).frame(minHeight: 50)
    }

    @ViewBuilder private var pairing: some View {
        Spacer()
        Button("Try sample") {
            sampleError = nil
            sample = try? Sample.load()
            chat = try? Conversations(sample: ChatSample.load())
        }
        if let setup {
            Button("Set Up…") { Task { await setup.open() } }
        }
        Button("Connect") {
            section = .chat
            Task { await desk.connect() }
        }
        .keyboardShortcut(.defaultAction)
    }

    private func browseSample(_ action: ChatRead) {
        do {
            switch action {
            case .employee(let id): try chat?.selectEmployee(id)
            case .moreEmployees: try chat?.moreEmployees()
            case .moreHistory: try chat?.moreHistory()
            case .poll, .start: return
            }
            sampleError = nil
        } catch { sampleError = (error as? ChatError ?? .invalid).description }
    }
}

/// The first screen, and an inbox with nothing to show. On its own so that a test can measure it.
struct Placeholder: View {
    let desk: DeskSession
    let title: String

    var body: some View {
        ContentUnavailableView {
            PageTitle(title, systemImage: desk.paired ? "tray" : "lock")
        } description: {
            if desk.paired, let inbox = desk.inbox {
                Text(inbox.freshness())
                Text("Team summary unavailable")
            } else if !desk.paired && !desk.busy {
                Text("Choose Connect to chat with your employees on this Mac. Desk stays connected after you quit. First time here? Choose Set Up.")
            }
        }.fillsPage()
    }
}

/// The title of an empty page, on as many lines as it needs. By itself macOS 14 keeps it to one and cuts off the rest.
struct PageTitle: View {
    let title, systemImage: String

    init(_ title: String, systemImage: String) { (self.title, self.systemImage) = (title, systemImage) }

    var body: some View {
        Label {
            Text(title).lineLimit(nil).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: systemImage)
        }
    }
}

extension View {
    /// All the room under the top bar. At its own height an empty page lets the bar sink to the middle of the window with it.
    func fillsPage() -> some View { frame(maxWidth: .infinity, maxHeight: .infinity) }
}

/// Above the chat when it can't be read. On its own so that a test can show it without the whole app.
struct ChatTrouble: View {
    var body: some View {
        Text("Can’t update this chat right now. Trying again…").font(DeskStyle.small)
            .foregroundStyle(DeskStyle.quiet).modifier(TopStrip())
    }
}

/// A line at the top of the window, clear of its close and zoom buttons.
private struct TopStrip: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(.leading, 84).padding(.trailing, 16).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct InboxView: View {
    let inbox: Inbox
    let sample: Sample?
    let desk: DeskSession

    @State private var showingTags = false
    @State private var showingBlockers = false

    var body: some View {
        List {
            if sample == nil {
                Section("Team") {
                    if desk.pinsUnavailable {
                        Label("Couldn’t refresh questions. Showing the last update.", systemImage: "exclamationmark.triangle")
                    } else if inbox.questionsIncomplete {
                        Label("Some questions are unavailable.", systemImage: "exclamationmark.triangle")
                    }
                    if let rows = inbox.teamRows, !rows.isEmpty {
                        ForEach(rows) { row in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(row.name).font(.headline)
                                    Spacer(minLength: 0)
                                    Text(row.needsLabel(readFailed: desk.pinsUnavailable))
                                        .font(.callout.weight(.medium))
                                        .multilineTextAlignment(.trailing)
                                        .padding(.horizontal, 8).padding(.vertical, 4)
                                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                                }
                                .fixedSize(horizontal: false, vertical: true)
                                Text(row.status)
                                Text(row.usage()).font(.callout).foregroundStyle(.secondary)
                                    .help("Estimated subscription usage, not a bill.")
                                ForEach(row.questions) { item in
                                    Divider()
                                    LiveRow(item: item, desk: desk)
                                }
                            }.padding(.vertical, 8)
                        }
                    } else {
                        Text("Team summary unavailable").foregroundStyle(.secondary)
                    }
                }
            }
            Section("Needs you") {
                ForEach(inbox.remainingNeeds) { item in
                    Entry(item: item) {
                        if let sample, item.ref.id == sample.question.question_id {
                            Text(sample.question.body)
                            AnswerField(question: sample.question)
                        } else {
                            LiveRow(item: item, desk: desk)
                        }
                    }
                }
            }
            Section("Worth noticing") {
                if sample != nil {
                    Button("Explore sample tags") { showingTags = true }
                        .sheet(isPresented: $showingTags) { TagBrowser() }
                }
                ForEach(inbox.worth_noticing) { item in
                    Entry(item: item) { Text(item.title) }
                }
            }
            Section("Blockers") {
                if sample != nil {
                    Button("Explore more sample blockers") { showingBlockers = true }
                        .sheet(isPresented: $showingBlockers) {
                            BlockerBrowser()
                        }
                }
                if !inbox.blockers.isEmpty {
                    WaitRows(snapshot: BlockerSnapshot(inbox: inbox))
                        .id(inbox.snapshotID)
                }
            }
            Section("You could") {
                ForEach(inbox.you_could) { item in
                    Entry(item: item) {
                        if sample != nil {
                            Text(item.title)
                            SuggestionButtons()
                        } else {
                            LiveRow(item: item, desk: desk)
                        }
                    }
                }
            }
        }
        .listStyle(.inset)
        .safeAreaInset(edge: .top) {
            if sample == nil {
                Text(inbox.freshness()).font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal).padding(.vertical, 8)
                    .background(.bar)
            }
        }
    }
}

private struct WaitRows: View {
    let snapshot: BlockerSnapshot
    @State private var filter = BlockerSnapshot.Filter.all

    var body: some View {
        WaitFilter(snapshot: snapshot, filter: $filter)
        let rows = snapshot.rows(filter)
        if rows.isEmpty {
            Text("No matching waits · Try another filter.").foregroundStyle(.secondary)
        }
        ForEach(rows) { item in
            Entry(item: item) {
                Text(item.title)
                if let reason = item.waiting_for, !reason.isEmpty { Text(reason) }
                let people = (item.on_whom ?? []).joined(separator: ", ")
                Text("Waiting on: \(people.isEmpty ? "Unknown" : people) · Since: \(item.waitStart)")
                    .foregroundStyle(.secondary)
                if let wake = item.wake_at { Text("Scheduled wake: \(wake)") }
            }
        }
    }
}

private struct Entry<Content: View>: View {
    let item: Item
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(item.employee).fontWeight(.semibold)
                if let project = item.ref.project {
                    Text(project).font(.callout).foregroundStyle(.secondary)
                }
            }
            content()
        }
        .padding(.vertical, 8)
    }
}

private struct AnswerField: View {
    let question: Question
    @State private var text = ""
    @State private var saved = false

    var body: some View {
        if saved {
            Label(text, systemImage: "checkmark.circle")
            Button("Edit sample reply") { saved = false }
        } else {
            HStack {
                TextField("Your answer", text: $text, axis: .vertical)
                    .lineLimit(1...5)
                Button("Save sample reply") { saved = true }
                    .buttonStyle(.borderedProminent)
                    .disabled((try? question.submission(answer: text)) == nil)
            }
        }
    }
}

private struct SuggestionButtons: View {
    @State private var answer: String?

    var body: some View {
        HStack {
            Button("Yes") { answer = "yes" }
            Button("No") { answer = "no" }
            if let answer {
                Text("Sample reply: \(answer)").foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.bordered)
    }
}

// Both Admin lists and Chat use the same snapshot. Reading it never
// fetches answer credentials or changes the state of a pin.
struct QuestionText: View {
    let item: Item

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let text = item.body, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(verbatim: text).textSelection(.enabled)
            } else {
                Text(verbatim: item.title).textSelection(.enabled)
                if !item.canAnswer {
                    Text("Preview only").font(.caption).foregroundStyle(.secondary)
                }
            }
            if !item.canAnswer {
                Text(verbatim: "Reply in Chat with " + item.employee + ". This won’t close the question. An approval is given on its card there.")
                    .font(.callout)
            }
        }
        .lineLimit(nil)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct LiveRow: View {
    let item: Item
    let desk: DeskSession

    var body: some View {
        if let editor = desk.editor, editor.itemID == item.id {
            Label("Reviewing question", systemImage: "text.bubble")
        } else {
            QuestionText(item: item)
            if item.canAnswer {
                Button("Review question") { Task { await desk.open(item) } }
                    .buttonStyle(.bordered)
                    .disabled(desk.busy || desk.editor != nil || desk.recovery != nil)
            }
        }
    }
}

struct LiveAnswer: View {
    let desk: DeskSession
    let editor: DeskSession.Editor
    let suggestion: Bool
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Question from " + editor.employee).font(.headline).lineLimit(2)
            ScrollView {
                Text(editor.question.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(height: 180)
            Divider()
            controls
        }
    }

    @ViewBuilder private var controls: some View {
        if let result = desk.result {
            if case .received = result {
                Label("Answer sent", systemImage: "checkmark.circle")
            }
            Text(result.description).lineLimit(3).textSelection(.enabled)
            if case .unconfirmed(let bytes) = result {
                if let payload = try? JSONDecoder().decode([String: String].self, from: bytes),
                   let answer = payload["answer"] {
                    ScrollView { Text(answer).textSelection(.enabled) }.frame(height: 60)
                }
                HStack {
                    Button("Retry identical answer") { Task { await desk.retry(editor) } }
                    Button("Discard local retry", role: .destructive) { desk.close() }
                }
                .buttonStyle(.bordered)
            } else {
                Button("Close and refresh") {
                    desk.close()
                    Task { await desk.refresh() }
                }
                .buttonStyle(.bordered)
            }
        } else {
            if suggestion {
                Text("Replies only, not approvals.").foregroundStyle(.secondary)
            }
            if !suggestion && draft.isEmpty {
                HStack {
                    Text("Insert text:").foregroundStyle(.secondary)
                    Button("Yes") { draft = "Yes" }
                    Button("No") { draft = "No" }
                }.buttonStyle(.bordered)
            }
            HStack {
                if suggestion {
                    Button("Yes") { submit("yes") }
                    Button("No") { submit("no") }
                } else {
                    TextField("Your answer", text: $draft, axis: .vertical)
                        .lineLimit(1...5)
                    Button("Send answer") { submit(draft) }
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled((try? editor.question.submission(answer: draft)) == nil)
                }
                Button("Cancel") { desk.close() }
            }
            .buttonStyle(.bordered)
        }
    }

    private func submit(_ text: String) {
        Task { await desk.answer(editor, text) }
    }
}
