import Foundation

/// What Desk needs to reconnect after a relaunch. The cookie is a bearer secret:
/// a store must never put it in a file, preference, argument or log.
public struct SavedSession: Codable, Equatable, Sendable {
    let cookie: String
    let port: UInt16

    init?(cookie: String, port: UInt16) {
        guard port > 0, cookie.hasPrefix("desk="), cookie.utf8.count == 69,
              cookie.dropFirst(5).allSatisfy({ $0.isHexDigit && $0.isASCII }) else { return nil }
        self.cookie = cookie
        self.port = port
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard let saved = SavedSession(cookie: try values.decode(String.self, forKey: .cookie),
                                       port: try values.decode(UInt16.self, forKey: .port)) else {
            throw CocoaError(.coderInvalidValue)
        }
        self = saved
    }
}

@MainActor public protocol SessionStore {
    /// nil when nothing is saved. Throws when something may be saved but can't be read.
    func load() throws -> SavedSession?
    func save(_ session: SavedSession) throws
    func remove() throws
}
