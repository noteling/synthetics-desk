import Foundation
import Security
import DeskCore

/// One item in the user's login keychain.
///
/// macOS ties the item to the app's signing identity. Builds signed by the same Developer ID
/// team share one item, so an update stays connected: a later build may read and overwrite the
/// item, though only the build that created it may delete it. An ad-hoc build is identified only by its
/// code hash: another build can neither read nor replace its item. Its account name therefore
/// carries the hash, and the next build starts without a saved session instead of being blocked.
struct KeychainStore: SessionStore {
    struct Failure: Error { let status: OSStatus }

    var service = "org.noteling.SyntheticsDesk.session"
    var account = Self.owner
    var keychain: SecKeychain? // tests use a scratch file; nil is the login keychain
    var delete: (CFDictionary) -> OSStatus = { SecItemDelete($0) }
    private static let blank = Data("-".utf8) // what's left when macOS refuses the deletion

    static let owner: String = {
        var code: SecCode?
        var still: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &still) == errSecSuccess, let still,
              SecCodeCopySigningInformation(still, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let details = info as? [CFString: Any] else { return "unsigned" }
        return name(for: details)
    }()

    static func name(for details: [CFString: Any]) -> String {
        if let team = details[kSecCodeInfoTeamIdentifier] as? String { return "team-" + team }
        guard let hash = details[kSecCodeInfoUnique] as? Data else { return "unsigned" }
        return hash.map { String(format: "%02x", $0) }.joined()
    }

    private var item: [CFString: Any] {
        // A refused read must fail, not open a password dialog.
        SecKeychainSetUserInteractionAllowed(false)
        return [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }

    private var search: [CFString: Any] {
        var query = item
        if let keychain { query[kSecMatchSearchList] = [keychain] }
        return query
    }

    func load() throws -> SavedSession? {
        var query = search
        query[kSecReturnData] = true
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = found as? Data else { throw Failure(status: status) }
        if data == Self.blank { return nil }
        return try JSONDecoder().decode(SavedSession.self, from: data)
    }

    func save(_ session: SavedSession) throws {
        let secret = try JSONEncoder().encode(session)
        guard try !overwrite(with: secret) else { return }
        var query = item
        if let keychain { query[kSecUseKeychain] = keychain }
        query[kSecAttrLabel] = "Synthetics Desk connection"
        query[kSecValueData] = secret
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    func update(_ session: SavedSession) throws {
        // A blanked item is still an item, so an overwrite alone would bring its login back.
        guard try load() != nil else { return }
        _ = try overwrite(with: JSONEncoder().encode(session))
    }

    func remove() throws {
        let status = delete(search as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound { return }
        guard try overwrite(with: Self.blank), try load() == nil else { throw Failure(status: status) }
    }

    /// False when there is no item.
    private func overwrite(with data: Data) throws -> Bool {
        let status = SecItemUpdate(search as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw Failure(status: status) }
        return true
    }
}
