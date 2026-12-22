import CryptoKit
import Foundation
import LocalAuthentication
import Security

struct TouchEnrollment {
    let wrapped, publicKey, proof: Data
}

protocol TouchKey {
    var wrapped: Data { get }
    var publicKey: Data { get }
    func sign(_ challenge: Data) throws -> Data
}

protocol TouchAttempt {
    func prepare(reason: String, reuse: TimeInterval, fallback: String) throws
    func create(_ flags: SecAccessControlCreateFlags, accessibility: CFString) throws -> any TouchKey
    func restore(_ wrapped: Data) throws -> any TouchKey
    func invalidate()
}

struct TouchSigner {
    enum Failure: Error { case unavailable }
    let attempt: () -> any TouchAttempt

    // Only for an authenticated, serialized setup/service transaction. The
    // caller supplies canonical single-use bytes; no arbitrary signing UI.
    static var device: Self { Self { DeviceAttempt() } }

    func enroll(challenge: Data) throws -> TouchEnrollment {
        try perform("Enroll Touch ID for Synthetics Desk", challenge) { session in
            let key = try session.create([.privateKeyUsage, .biometryCurrentSet],
                                         accessibility: kSecAttrAccessibleWhenUnlockedThisDeviceOnly)
            let wrapped = key.wrapped
            guard !wrapped.isEmpty else { throw Failure.unavailable }
            let publicKey = key.publicKey
            return TouchEnrollment(wrapped: wrapped, publicKey: publicKey,
                                   proof: try proof(key, publicKey, challenge))
        }
    }

    func open(challenge: Data, wrapped: Data, pinned: Data) throws -> Data {
        guard !wrapped.isEmpty else { throw Failure.unavailable }
        return try perform("Open Synthetics Desk", challenge) { session in
            let key = try session.restore(wrapped)
            guard key.publicKey == pinned else { throw Failure.unavailable }
            return try proof(key, pinned, challenge)
        }
    }

    private func proof(_ key: any TouchKey, _ bytes: Data, _ challenge: Data) throws -> Data {
        let verifier = try P256.Signing.PublicKey(x963Representation: bytes)
        let signature = try key.sign(challenge)
        guard verifier.isValidSignature(try .init(derRepresentation: signature), for: challenge)
        else { throw Failure.unavailable }
        return signature
    }

    private func perform<T>(_ reason: String, _ challenge: Data,
                            _ operation: (any TouchAttempt) throws -> T) throws -> T {
        guard !challenge.isEmpty else { throw Failure.unavailable }
        let session = attempt()
        defer { session.invalidate() }
        do {
            try session.prepare(reason: reason, reuse: 0, fallback: "")
            return try operation(session)
        } catch {
            throw Failure.unavailable
        }
    }
}

private struct DeviceAttempt: TouchAttempt {
    private let context = LAContext()

    func prepare(reason: String, reuse: TimeInterval, fallback: String) throws {
        context.localizedReason = reason
        context.localizedFallbackTitle = fallback
        context.touchIDAuthenticationAllowableReuseDuration = reuse
        guard SecureEnclave.isAvailable,
              context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil),
              context.biometryType == .touchID else { throw TouchSigner.Failure.unavailable }
    }

    func create(_ flags: SecAccessControlCreateFlags, accessibility: CFString) throws -> any TouchKey {
        guard let acl = SecAccessControlCreateWithFlags(nil, accessibility, flags, nil)
        else { throw TouchSigner.Failure.unavailable }
        return DeviceKey(key: try .init(accessControl: acl, authenticationContext: context))
    }

    func restore(_ wrapped: Data) throws -> any TouchKey {
        DeviceKey(key: try .init(dataRepresentation: wrapped, authenticationContext: context))
    }

    func invalidate() { context.invalidate() }
}

private struct DeviceKey: TouchKey {
    let key: SecureEnclave.P256.Signing.PrivateKey
    var wrapped: Data { key.dataRepresentation }
    var publicKey: Data { key.publicKey.x963Representation }
    func sign(_ challenge: Data) throws -> Data {
        try key.signature(for: challenge).derRepresentation
    }
}
