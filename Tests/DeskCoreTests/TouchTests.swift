import CryptoKit
import Foundation
import Security
import Testing
@testable import DeskCore

private let challenge = Data(repeating: 1, count: 32)
private let blob = Data([7])
private enum Stop: Error { case cancelled }

private final class Attempt: TouchAttempt, TouchKey {
    let key = P256.Signing.PrivateKey()
    var publicKey: Data { key.publicKey.x963Representation }
    var wrapped = blob
    var trace = [String]()
    var cancel = false
    var wrong = false
    func prepare(reason: String, reuse: TimeInterval, fallback: String) throws {
        #expect(!reason.isEmpty && reuse == 0 && fallback.isEmpty)
        trace.append("prepare")
    }
    func create(_ flags: SecAccessControlCreateFlags, accessibility: CFString) throws -> any TouchKey {
        #expect(flags == [.privateKeyUsage, .biometryCurrentSet])
        #expect(CFEqual(accessibility, kSecAttrAccessibleWhenUnlockedThisDeviceOnly))
        trace.append("create")
        return self
    }
    func restore(_ wrapped: Data) throws -> any TouchKey {
        #expect(wrapped == blob)
        trace.append("restore")
        return self
    }
    func sign(_ bytes: Data) throws -> Data {
        trace.append("sign")
        if cancel { throw Stop.cancelled }
        return try key.signature(for: wrong ? Data() : bytes).derRepresentation
    }
    func invalidate() { trace.append("invalidate") }
    func valid(_ proof: Data) throws -> Bool {
        key.publicKey.isValidSignature(try .init(derRepresentation: proof), for: challenge)
    }
}

@Test func touchEnrollment() throws {
    let a = Attempt()
    let result = try TouchSigner { a }.enroll(challenge: challenge)
    #expect(result.wrapped == blob && result.publicKey == a.publicKey)
    #expect(try a.valid(result.proof))
    #expect(a.trace == ["prepare", "create", "sign", "invalidate"])
}

@Test func touchEveryOpen() throws {
    var calls = 0
    let a = Attempt()
    let signer = TouchSigner { calls += 1; return a }
    for _ in 0..<2 {
        let proof = try signer.open(challenge: challenge, wrapped: blob, pinned: a.publicKey)
        #expect(try a.valid(proof))
    }
    #expect(calls == 2)
    #expect(a.trace == Array(repeating: ["prepare", "restore", "sign", "invalidate"], count: 2).flatMap { $0 })
}

@Test func touchRejectsSubstitutionBeforeSigning() {
    let a = Attempt()
    #expect(throws: TouchSigner.Failure.unavailable) {
        try TouchSigner { a }.open(challenge: challenge, wrapped: blob, pinned: Attempt().publicKey)
    }
    #expect(a.trace == ["prepare", "restore", "invalidate"])
}

@Test func touchCancellationIsFinal() {
    let a = Attempt()
    a.cancel = true
    #expect(throws: TouchSigner.Failure.unavailable) {
        try TouchSigner { a }.open(challenge: challenge, wrapped: blob, pinned: a.publicKey)
    }
    #expect(a.trace == ["prepare", "restore", "sign", "invalidate"])
}

@Test func touchBadProof() {
    let a = Attempt()
    a.wrong = true
    #expect(throws: TouchSigner.Failure.unavailable) { try TouchSigner { a }.enroll(challenge: challenge) }
    #expect(a.trace.last == "invalidate")
}

@Test func touchMissingMaterial() {
    let a = Attempt()
    let signer = TouchSigner { a }
    #expect(throws: TouchSigner.Failure.unavailable) { try signer.enroll(challenge: Data()) }
    #expect(throws: TouchSigner.Failure.unavailable) {
        try signer.open(challenge: challenge, wrapped: Data(), pinned: a.publicKey)
    }
    #expect(a.trace.isEmpty)
    a.wrapped = Data()
    #expect(throws: TouchSigner.Failure.unavailable) { try signer.enroll(challenge: challenge) }
    #expect(a.trace == ["prepare", "create", "invalidate"])
}
