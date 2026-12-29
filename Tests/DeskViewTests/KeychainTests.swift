import Foundation
import Security
import Testing
@testable import DeskCore
@testable import SyntheticsDesk

// A scratch keychain file, never the login keychain or its search list.
@MainActor @Test func keychainRoundTrip() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let path = folder.appendingPathComponent("scratch.keychain-db").path
    var created: SecKeychain?
    try #require(SecKeychainCreate(path, 7, "scratch", false, nil, &created) == errSecSuccess)
    let keychain = try #require(created)

    let store = KeychainStore(service: "scratch.desk", account: "build-a", keychain: keychain)
    #expect(try store.load() == nil)
    try store.remove()
    let secret = String(repeating: "ab", count: 32)
    let first = try #require(SavedSession(cookie: "desk=" + secret, port: 8766))
    let second = try #require(SavedSession(cookie: "desk=" + String(repeating: "cd", count: 32), port: 9898))
    try store.save(first)
    #expect(try store.load() == first)
    try store.save(second)
    #expect(try store.load() == second)

    // New names go into the same item.
    var named = second
    named.people = [try #require(SavedPerson(id: "cedar", name: "Cedar"))]
    try store.update(named)
    #expect(try store.load() == named)
    try store.save(second)
    #expect(try store.load() == second)

    // Another build has its own item and leaves this one alone.
    let update = KeychainStore(service: "scratch.desk", account: "build-b", keychain: keychain)
    #expect(try update.load() == nil)
    try update.update(named) // Names never add an item.
    #expect(try update.load() == nil)
    try update.save(first)
    try update.remove()
    #expect(try store.load() == second)

    // An update may overwrite an earlier signed build's item but not delete it.
    var later = store
    later.delete = { _ in errSecInvalidOwnerEdit }
    #expect(try later.load() == second)
    try later.remove()
    #expect(try later.load() == nil && store.load() == nil)
    try later.update(named) // Nor bring back a login that was blanked.
    #expect(try later.load() == nil && store.load() == nil)
    try later.save(first)
    #expect(try store.load() == first)

    try store.save(first)
    let raw = try Data(contentsOf: URL(fileURLWithPath: path))
    #expect(!raw.isEmpty && raw.range(of: Data(secret.utf8)) == nil)

    #expect(SecKeychainLock(keychain) == errSecSuccess)
    #expect(throws: KeychainStore.Failure.self) { try store.load() }
    #expect(SecKeychainUnlock(keychain, 7, "scratch", true) == errSecSuccess)
    try store.remove()
    #expect(try store.load() == nil)
}

@MainActor @Test func itemsAreNamedByTeamOrElseByCodeHash() {
    let a = Data([0x0a, 0xff]), b = Data([0x0b, 0xff])
    #expect(KeychainStore.name(for: [kSecCodeInfoUnique: a]) == "0aff")
    #expect(KeychainStore.name(for: [kSecCodeInfoUnique: b]) == "0bff")
    for hash in [a, b] {
        #expect(KeychainStore.name(for: [kSecCodeInfoUnique: hash, kSecCodeInfoTeamIdentifier: "TEAM"]) == "team-TEAM")
    }
    #expect(KeychainStore.owner != "unsigned")
}
