import Foundation
import Security
import XPC

/// Opposite release, from the independent installation policy only.
/// Broker and Desk both need this gate. No entitlements allowed in v1.
struct PeerPin {
    let uid: uid_t
    let executable: String
    let hashes: [Data]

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
    func arm(_ connection: xpc_connection_t) -> Bool {
        arm { xpc_connection_set_peer_code_signing_requirement(connection, $0) }
    }

    func accepts(uid actual: uid_t, path: String, flags: UInt32, entitlements: Set<String>) -> Bool {
        actual == uid && path.utf8.elementsEqual(executable.utf8) &&
            flags & 0x10000 != 0 && entitlements.isEmpty // CS_RUNTIME
    }

    // Only original incoming dictionaries; derive sender from message audit token.
    func verifies(_ message: xpc_object_t) -> Bool {
        var code: SecCode?
        var requirement: SecRequirement?
        var disk: SecStaticCode?
        var info: CFDictionary?
        guard let rule, xpc_get_type(message) == XPC_TYPE_DICTIONARY,
              let remote = xpc_dictionary_get_remote_connection(message),
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              let requirement,
              SecCodeCreateWithXPCMessage(message, [], &code) == errSecSuccess, let code,
              SecCodeCheckValidity(code, [], requirement) == errSecSuccess,
              SecCodeCopyStaticCode(code, [], &disk) == errSecSuccess, let disk,
              SecStaticCodeCheckValidity(disk, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess,
              SecCodeCopySigningInformation(disk, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let fields = info as? [String: Any],
              let url = fields[kSecCodeInfoMainExecutable as String] as? URL, url.isFileURL,
              let flags = fields[kSecCodeInfoFlags as String] as? UInt32 else { return false }
        let raw = fields[kSecCodeInfoEntitlementsDict as String]
        guard let entries = (raw ?? [:]) as? [String: Any] else { return false }
        return accepts(uid: xpc_connection_get_euid(remote), path: url.path,
                       flags: flags, entitlements: Set(entries.keys))
    }
}
