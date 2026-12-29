import Foundation

/// A name Desk may show before the desk answers. Never messages, questions or status.
public struct SavedPerson: Codable, Equatable, Identifiable, Sendable {
    public let id, name: String

    init?(id: String, name: String) {
        guard valid(id), (1...200).contains(name.utf8.count) else { return nil }
        self.id = id
        self.name = name
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard let person = SavedPerson(id: try values.decode(String.self, forKey: .id),
                                       name: try values.decode(String.self, forKey: .name)) else {
            throw CocoaError(.coderInvalidValue)
        }
        self = person
    }

    static let most = 100

    /// One name that can't be saved costs only itself, not the whole list at the next launch.
    static func list(_ people: [ChatEmployee]) -> [SavedPerson] {
        Array(people.compactMap { SavedPerson(id: $0.id, name: $0.name) }.prefix(most))
    }
}

/// What Desk needs to reconnect after a relaunch. The cookie is a bearer secret:
/// a store must never put it in a file, preference, argument or log.
public struct SavedSession: Codable, Equatable, Sendable {
    let cookie: String
    let port: UInt16
    /// nil when there are none. Desk 0.3.0 and older ignore them and keep the login.
    var people: [SavedPerson]?

    init?(cookie: String, port: UInt16) {
        guard port > 0, cookie.hasPrefix("desk="), cookie.utf8.count == 69,
              cookie.dropFirst(5).allSatisfy({ $0.isHexDigit && $0.isASCII }) else { return nil }
        self.cookie = cookie
        self.port = port
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard var saved = SavedSession(cookie: try values.decode(String.self, forKey: .cookie),
                                       port: try values.decode(UInt16.self, forKey: .port)) else {
            throw CocoaError(.coderInvalidValue)
        }
        // Damaged names mean no names. They never cost the login.
        if let people = try? values.decode([SavedPerson].self, forKey: .people),
           (1...SavedPerson.most).contains(people.count), Set(people.map(\.id)).count == people.count {
            saved.people = people
        }
        self = saved
    }
}

@MainActor public protocol SessionStore {
    /// nil when nothing is saved. Throws when something may be saved but can't be read.
    func load() throws -> SavedSession?
    func save(_ session: SavedSession) throws
    /// Replaces what is saved. When nothing is, it stays that way: a login that was removed must not come back.
    func update(_ session: SavedSession) throws
    func remove() throws
}
