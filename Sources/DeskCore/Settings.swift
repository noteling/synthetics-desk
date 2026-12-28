import Foundation

/// One value of a settings file, as the service describes it. Desk draws it without knowing what the file is for.
public struct SettingNode: Codable, Identifiable {
    public enum Kind: String, Codable { case object, array, string, number, boolean }
    public struct Field: Codable, Identifiable {
        public let name: String
        public var node: SettingNode
        public var id: UUID { node.id }
        public var label: String { node.label ?? name }
    }

    public private(set) var id = UUID()
    public let type: Kind
    public let label, help: String?
    public let readOnly: Bool
    public let choices: [String]
    /// "absent" (not in the file) or "null", until it is filled in. The service then leaves it as it was.
    public private(set) var state: String?
    private let unset: String?
    private var text = ""
    private var flag = false
    public var fields = [Field]()
    public var items = [SettingNode]()
    private var row = [SettingNode]()  // none or one: a struct can't hold itself
    public private(set) var added = false

    private enum Key: String, CodingKey {
        case type, label, help, choices, state, value, fields, items, row
        case readOnly = "read_only"
    }

    public init(from decoder: any Decoder) throws {
        let box = try decoder.container(keyedBy: Key.self)
        type = try box.decode(Kind.self, forKey: .type)
        label = try box.decodeIfPresent(String.self, forKey: .label)
        help = try box.decodeIfPresent(String.self, forKey: .help)
        readOnly = try box.decodeIfPresent(Bool.self, forKey: .readOnly) ?? false
        choices = try box.decodeIfPresent([String].self, forKey: .choices) ?? []
        state = try box.decodeIfPresent(String.self, forKey: .state)
        unset = state
        switch type {
        case .object: fields = try box.decode([Field].self, forKey: .fields)
        case .array:
            items = try box.decode([SettingNode].self, forKey: .items)
            row = try box.decodeIfPresent(SettingNode.self, forKey: .row).map { [$0] } ?? []
        case .boolean: flag = try box.decode(Bool.self, forKey: .value)
        case .string, .number: text = try box.decode(String.self, forKey: .value)
        }
    }

    /// What the service needs back. The label is only for its messages.
    public func encode(to encoder: any Encoder) throws {
        var box = encoder.container(keyedBy: Key.self)
        try box.encode(type, forKey: .type)
        try box.encodeIfPresent(label, forKey: .label)
        try box.encodeIfPresent(state, forKey: .state)
        switch type {
        case .object: try box.encode(fields, forKey: .fields)
        case .array: try box.encode(items, forKey: .items)
        case .boolean: try box.encode(flag, forKey: .value)
        case .string, .number: try box.encode(text, forKey: .value)
        }
    }

    public var isSet: Bool { state == nil }
    /// Setting it fills the field in. Emptying one that wasn't in the file takes it out again.
    public var value: String {
        get { text }
        set {
            text = newValue
            state = newValue.isEmpty ? unset : nil
        }
    }
    public var on: Bool {
        get { flag }
        set { flag = newValue; state = nil }
    }

    public var canAdd: Bool { type == .array && !readOnly && !row.isEmpty }
    public mutating func add() {
        guard canAdd, var new = row.first?.fresh() else { return }
        new.added = true
        items.append(new)
    }
    public mutating func remove(_ id: UUID) { items.removeAll { $0.id == id } }

    /// A new row's fields are other fields than the last new row's.
    private func fresh() -> Self {
        var copy = self
        copy.id = UUID()
        copy.fields = fields.map { Field(name: $0.name, node: $0.node.fresh()) }
        copy.items = items.map { $0.fresh() }
        return copy
    }

    /// The same content. Not ==, which would also have to compare identities.
    func matches(_ other: Self) -> Bool {
        type == other.type && state == other.state && text == other.text && flag == other.flag
            && fields.count == other.fields.count && items.count == other.items.count
            && zip(fields, other.fields).allSatisfy { $0.name == $1.name && $0.node.matches($1.node) }
            && zip(items, other.items).allSatisfy { $0.matches($1) }
    }

    /// A row was added and nothing written in it.
    var hasEmptyRow: Bool {
        items.contains { ($0.added && $0.isEmptyRow) || $0.hasEmptyRow } || fields.contains { $0.node.hasEmptyRow }
    }
    private var isEmptyRow: Bool {
        switch type {
        case .string, .number: return choices.isEmpty && !readOnly && text.isEmpty
        case .boolean: return false
        case .array: return false
        case .object:
            let written = fields.map(\.node).filter {
                ($0.type == .string || $0.type == .number) && $0.choices.isEmpty && !$0.readOnly
            }
            return !written.isEmpty && written.allSatisfy(\.isEmptyRow)
        }
    }
}

public struct SettingsBoard {
    public struct Tab: Decodable, Identifiable, Equatable { public let id, name: String }
    public struct Home: Decodable, Identifiable, Equatable {
        public let home, employee: String
        public var id: String { home }
    }
    public struct Place: Hashable {
        public let tab, home: String
        public init(tab: String, home: String) { self.tab = tab; self.home = home }
    }
    public enum Notice: Equatable {
        case saved(changed: Bool)
        /// Nothing was saved. His edits stay in the form.
        case refused(String)
        /// These edits can't be saved over what the file holds now, or Desk doesn't know what it holds.
        case reload(String)

        public var text: String {
            switch self {
            case .saved(false): return "Saved"
            case .saved(true): return "Saved, with corrections. The form shows what is in the file now."
            case .refused(let text), .reload(let text): return text
            }
        }
    }
    struct Form: Decodable {
        let file, version, nonce, token: String
        var form: SettingNode
        let receipt: String?
        let rewritten: Bool?
    }

    public internal(set) var tabs = [Tab]()
    public internal(set) var homes = [Home]()
    /// Why the deployment's tabs are off.
    public internal(set) var error: String?
    /// The service has said what tabs there are, or that it has never heard of them.
    public internal(set) var known = false
    public internal(set) var place: Place?
    public internal(set) var busy = false
    public internal(set) var notice: Notice?
    public internal(set) var trouble: String?
    var opened: Form?
    var reading: UUID?

    /// The form's old content may no longer be what the file holds. Until it is loaded again, saving or undoing
    /// would claim something Desk doesn't know.
    public var mustReload: Bool {
        if case .reload = notice { return true }
        return false
    }

    /// Without a tab, Desk looks as if it had no settings at all.
    public var visible: Bool { !tabs.isEmpty || error != nil }
    public var file: String? { opened?.file }
    public var root: SettingNode?
    public var changed: Bool {
        guard let root, let opened else { return false }
        return !root.matches(opened.form)
    }
}

extension DeskSession {
    static let settingsPath = "/api/v1/settings"
    static let settingsLost = "Desk got no answer, so this may or may not be saved. Load the file again to see."
    static let settingsUnread = "Desk couldn’t load this file right now. Try again."

    /// What the service offers. An older one has no such address, and Desk then shows no Settings.
    public func loadSettings() async {
        guard paired, let reply = await sideRequest(Self.settingsPath) else { return }
        struct Index: Decodable {
            let tabs: [SettingsBoard.Tab]
            let homes: [SettingsBoard.Home]
            let error: String?
        }
        if reply.status == 404 {
            settings = SettingsBoard()
            settings.known = true
        } else if reply.status == 200, let index = try? JSONDecoder().decode(Index.self, from: reply.body) {
            settings.tabs = index.tabs
            settings.homes = index.homes
            settings.error = index.error
            settings.known = true
            if let place = settings.place, !index.tabs.contains(where: { $0.id == place.tab })
                || !index.homes.contains(where: { $0.home == place.home }) {
                settings.place = nil
                settings.opened = nil
                settings.root = nil
            }
        }
    }

    /// Shows one file. Anything not saved in the form before it is gone: the view asks first.
    public func openSettings(_ place: SettingsBoard.Place) async {
        guard paired, settings.reading != nil || !settings.busy else { return }
        let id = UUID()
        settings.reading = id
        settings.busy = true
        // An unanswered save stays unanswered until this file has really been loaded.
        if settings.place != place || !settings.mustReload { settings.notice = nil }
        settings.place = place
        settings.opened = nil
        settings.root = nil
        settings.trouble = nil
        guard let reply = await sideRequest(path(place)), settings.reading == id else { return }
        settings.reading = nil
        settings.busy = false
        if reply.status == 200, show(reply.body) != nil {
            settings.notice = nil
            return
        }
        settings.trouble = reply.status == 200 ? "This Desk is too old to show this file. Update Desk."
            : words(reply.body) ?? Self.settingsUnread
    }

    public func undoSettings() {
        guard !settings.busy, !settings.mustReload else { return }
        settings.root = settings.opened?.form
        settings.notice = nil
    }

    public func saveSettings() async {
        guard paired, !settings.busy, !settings.mustReload, settings.changed, let place = settings.place,
              let root = settings.root, let opened = settings.opened else { return }
        if root.hasEmptyRow {
            settings.notice = .refused("Fill in the new row or remove it.")
            return
        }
        struct Submission: Encodable {
            let nonce, token, version: String
            let form: SettingNode
        }
        guard let body = try? JSONEncoder().encode(Submission(nonce: opened.nonce, token: opened.token,
                                                              version: opened.version, form: root)) else { return }
        settings.busy = true
        settings.notice = nil
        // The deployment's own check has 30 seconds, and the service needs a moment around it.
        guard let reply = await sideRequest(path(place), post: body, limit: 45) else { return }
        settings.busy = false
        guard settings.place == place else { return }
        switch reply.status {
        case 200:
            guard let form = show(reply.body), form.receipt == "saved" else {
                settings.notice = .reload(Self.settingsLost)
                return
            }
            settings.notice = .saved(changed: form.rewritten == true)
        case 409: settings.notice = .reload(words(reply.body) ?? Self.settingsLost)
        case 400, 403, 404, 413, 422, 503:
            settings.notice = .refused(words(reply.body) ?? "Desk couldn’t save this. Nothing was changed.")
        default: settings.notice = .reload(Self.settingsLost)
        }
    }

    private func path(_ place: SettingsBoard.Place) -> String {
        Self.settingsPath + "/" + place.tab + "/" + place.home
    }

    private func show(_ data: Data) -> SettingsBoard.Form? {
        guard let form = try? JSONDecoder().decode(SettingsBoard.Form.self, from: data) else { return nil }
        settings.opened = form
        settings.root = form.form
        return form
    }

    private func words(_ data: Data) -> String? {
        struct Failure: Decodable { let message: String? }
        guard let text = (try? JSONDecoder().decode(Failure.self, from: data))?.message, !text.isEmpty else { return nil }
        return text
    }
}
