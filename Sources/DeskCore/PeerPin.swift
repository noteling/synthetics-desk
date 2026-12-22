import Foundation
import Security
import XPC

/// Opposite release, from the independent installation policy only.
/// Broker and Desk both need this gate. No entitlements allowed in v1.
package struct PeerPin: Sendable {
    let uid: uid_t
    let executable: String
    let hashes: [Data]

    package init(uid: uid_t, executable: String, hashes: [Data]) {
        self.uid = uid
        self.executable = executable
        self.hashes = hashes
    }

    private var rule: String? {
        let parts = executable.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        guard uid != 0, uid != .max, executable.hasPrefix("/"),
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              !hashes.isEmpty, hashes.allSatisfy({ $0.count == 20 }) else { return nil }
        return "(" + hashes.map { hash in
            "cdhash H\"" + hash.map { String(format: "%02x", $0) }.joined() + "\""
        }.joined(separator: " or ") + ")"
    }

    func arm(_ install: (String) -> Int32) -> Bool {
        guard let rule else { return false }
        return install(rule) == 0
    }

    // Call exactly once before activation. Never reuse a failed connection.
    package func arm(_ connection: xpc_connection_t) -> Bool {
        arm { xpc_connection_set_peer_code_signing_requirement(connection, $0) }
    }

    func accepts(uid actual: uid_t, path: String, flags: UInt32, entitlements: Set<String>) -> Bool {
        actual == uid && path.utf8.elementsEqual(executable.utf8) &&
            flags & 0x10000 != 0 && entitlements.isEmpty // CS_RUNTIME
    }

    // Only original incoming dictionaries; derive sender from message audit token.
    package func verifiedHash(_ message: xpc_object_t) -> Data? {
        var code: SecCode?
        var requirement: SecRequirement?
        var disk: SecStaticCode?
        guard let rule, xpc_get_type(message) == XPC_TYPE_DICTIONARY,
              let remote = xpc_dictionary_get_remote_connection(message),
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              let requirement,
              SecCodeCreateWithXPCMessage(message, [], &code) == errSecSuccess, let code,
              SecCodeCheckValidity(code, [], requirement) == errSecSuccess,
              SecCodeCopyStaticCode(code, [], &disk) == errSecSuccess, let disk,
              SecStaticCodeCheckValidity(disk, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess else { return nil }
        return matchedHash(disk, actual: xpc_connection_get_euid(remote))
    }

    /// Standalone consumer only. Installer must attest runtime and no
    /// entitlements on every provisioned slice, including non-native ones.
    func validConsumer(service: uid_t) -> Bool {
        var requirement: SecRequirement?
        var disk: SecStaticCode?
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures)
        guard let rule,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              let requirement,
              SecStaticCodeCreateWithPath(URL(fileURLWithPath: executable) as CFURL, [], &disk) == errSecSuccess,
              let disk, SecStaticCodeCheckValidity(disk, flags, requirement) == errSecSuccess
        else { return false }
        return matchedHash(disk, actual: service) != nil
    }

    private func matchedHash(_ disk: SecStaticCode, actual: uid_t) -> Data? {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(disk, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let fields = info as? [String: Any],
              let url = fields[kSecCodeInfoMainExecutable as String] as? URL, url.isFileURL,
              let flags = fields[kSecCodeInfoFlags as String] as? UInt32 else { return nil }
        let raw = fields[kSecCodeInfoEntitlementsDict as String]
        guard let entries = (raw ?? [:]) as? [String: Any] else { return nil }
        guard accepts(uid: actual, path: url.path, flags: flags, entitlements: Set(entries.keys)),
              let hash = fields[kSecCodeInfoUnique as String] as? Data,
              hashes.contains(hash) else { return nil }
        return hash
    }
}

extension PeerPin {
    /// Only the dedicated non-root broker may run the immutable consumer.
    func consumer() -> HistoryChild? {
        let service = geteuid()
        guard getuid() == service, uid == service,
              let fd = InstallPath.acquire(executable, .binary, service: service)
        else { return nil }
        defer { close(fd) }
        guard validConsumer(service: service) else { return nil }
        return HistoryChild(executable: executable)
    }
}

extension PeerPin {
    var configured: Bool { rule != nil }
}
