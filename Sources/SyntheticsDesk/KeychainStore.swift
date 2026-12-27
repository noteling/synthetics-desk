import Foundation
import Security
import DeskCore

/// One item in the user's login keychain, readable without a prompt only by this exact build.
///
/// Desk is ad-hoc signed, so macOS identifies it by code hash: another build can neither read
/// nor replace this build's item. The account name therefore carries the hash, and an updated
/// app starts without a saved session instead of being blocked by an item it can't change.
struct KeychainStore: SessionStore {
    struct Failure: Error { let status: OSStatus }

    var service = "org.noteling.SyntheticsDesk.session"
    var account = Self.build
    var keychain: SecKeychain? // tests use a scratch file; nil is the login keychain

    static let build: String = {
        var code: SecCode?
        var still: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &still) == errSecSuccess, let still,
              SecCodeCopySigningInformation(still, [], &info) == errSecSuccess,
              let hash = (info as? [CFString: Any])?[kSecCodeInfoUnique] as? Data else { return "unsigned" }
        return hash.map { String(format: "%02x", $0) }.joined()
    }()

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
        return try JSONDecoder().decode(SavedSession.self, from: data)
    }

    func save(_ session: SavedSession) throws {
        try remove()
        var query = item
        if let keychain { query[kSecUseKeychain] = keychain }
        query[kSecAttrLabel] = "Synthetics Desk connection"
        query[kSecValueData] = try JSONEncoder().encode(session)
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    func remove() throws {
        let status = SecItemDelete(search as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}
