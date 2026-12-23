import Testing
import Foundation
import CryptoKit
@testable import DeskCore

private let scope = BrokerScope(installation: "i", generation: "g", owner: "o",
                                pairs: [.init(home: "h", employee: "e")])
private let grant = SetupGrant(scope: scope, setupPeer: Data(repeating: 2, count: 20),
                               deskPeer: Data(repeating: 3, count: 20), transaction: Data(repeating: 4, count: 32))
private func binding(_ peer: Data = grant.deskPeer, blob: Data = Data([1])) -> DeskBinding {
    DeskBinding(scope: scope, publicKey: P256.Signing.PrivateKey().publicKey.x963Representation,
                wrapped: blob, peer: peer)
}
private func fixture(_ body: (Int32, URL) throws -> Void) throws {
    let dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("store-" + UUID().uuidString)
    try #require(mkdir(dir.path, 0o700) == 0)
    defer { try? FileManager.default.removeItem(at: dir) }
    #expect(chmod(dir.path, 0o700) == 0)
    let fd = open(dir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    try #require(fd >= 0)
    defer { close(fd) }
    try body(fd, dir.appendingPathComponent("binding"))
}

@Test func bindingStorePublish() throws {
    try fixture { fd, path in
        let b = binding()
        let store = BindingStore(directory: fd) { grant }
        #expect(store.load() == nil)
        #expect(store.commitIfCurrent(grant, binding: b, unexpired: { true }))
        let fresh = BindingStore(directory: fd) { nil }
        #expect(fresh.load() == b)
        #expect(!BindingStore(directory: fd) { grant }.commitIfCurrent(grant, binding: binding(), unexpired: { true }))
        #expect(store.load() == b)
        try #require(chmod(path.path, 0o644) == 0)
        #expect(store.load() == nil)
        #expect(chmod(path.path, 0o600) == 0)
        let other = path.path + "-other"
        #expect(link(path.path, other) == 0)
        #expect(store.load() == nil)
        #expect(unlink(path.path) == 0)
        #expect(symlink(other, path.path) == 0)
        #expect(store.load() == nil)
        #expect(!store.commitIfCurrent(grant, binding: b, unexpired: { true }))
    }
}

@Test func bindingStoreReject() throws {
    try fixture { fd, path in
        let b = binding()
        let changed = SetupGrant(scope: scope, setupPeer: grant.setupPeer,
                                 deskPeer: grant.deskPeer, transaction: Data(repeating: 5, count: 32))
        let store = BindingStore(directory: fd) { grant }
        #expect(!store.commitIfCurrent(changed, binding: b, unexpired: { true }))
        #expect(!store.commitIfCurrent(grant, binding: binding(grant.setupPeer), unexpired: { true }))
        #expect(!store.commitIfCurrent(grant, binding: binding(blob: Data()), unexpired: { true }))
        #expect(!store.commitIfCurrent(grant, binding: binding(blob: Data(count: 1048576)), unexpired: { true }))
        #expect(!BindingStore(directory: fd) { nil }.commitIfCurrent(grant, binding: b, unexpired: { true }))
        #expect(fchmod(fd, 0o755) == 0)
        #expect(!store.commitIfCurrent(grant, binding: b, unexpired: { true }))
        #expect(fchmod(fd, 0o700) == 0)
        #expect(!FileManager.default.fileExists(atPath: path.path))
        #expect(store.commitIfCurrent(grant, binding: b, unexpired: { true }))
        #expect(fchmod(fd, 0o755) == 0)
        #expect(store.load() == nil)
        #expect(fchmod(fd, 0o700) == 0)
        #expect(store.load() == b)
    }
}

@Test func bindingStoreExact() throws {
    try fixture { fd, path in
        let b = binding()
        let store = BindingStore(directory: fd) { grant }
        let other = BrokerScope(installation: "i", generation: "old", owner: "o", pairs: scope.pairs)
        #expect(!store.commitIfCurrent(grant, binding: DeskBinding(scope: other, publicKey: b.publicKey,
                                                                   wrapped: b.wrapped, peer: b.peer), unexpired: { true }))
        try #require(store.commitIfCurrent(grant, binding: b, unexpired: { true }))
        let file = try FileHandle(forWritingTo: path)
        defer { try? file.close() }
        try file.seekToEnd()
        try file.write(contentsOf: Data([32]))
        #expect(store.load() == nil)
    }
}

@Test func bindingStoreExpiry() throws {
    try fixture { fd, path in
        var time = ContinuousClock.now
        let attempt = BrokerEnroll(now: { time })
        let challenge = try #require(attempt.begin(grant))
        let key = P256.Signing.PrivateKey()
        let result = TouchEnrollment(wrapped: Data([1]), publicKey: key.publicKey.x963Representation,
                                     proof: try key.signature(for: challenge).derRepresentation)
        let store = BindingStore(directory: fd) {
            time += .seconds(60) // grant still matches but staging ran past deadline
            return grant
        }
        #expect(!attempt.finish(grant, result: result, store: store))
        #expect(!FileManager.default.fileExists(atPath: path.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: path.deletingLastPathComponent().path).isEmpty)
    }
}

@Test func bindingStoreACL() throws {
    try fixture { fd, path in
        let store = BindingStore(directory: fd) { grant }
        try #require(store.commitIfCurrent(grant, binding: binding(), unexpired: { true }))
        try #require(store.load() != nil)
        // Add a restrictive ACE to the disposable file only, preserving 0600.
        let chmod = Process()
        chmod.executableURL = URL(fileURLWithPath: "/bin/chmod")
        chmod.arguments = ["+a", "everyone deny execute", path.path]
        try chmod.run()
        chmod.waitUntilExit()
        try #require(chmod.terminationStatus == 0)
        var st = stat()
        try #require(stat(path.path, &st) == 0 && st.st_mode == S_IFREG | 0o600)
        #expect(store.load() == nil)
    }
}

@Test func bindingStoreSpent() throws {
    try fixture { fd, path in
        let b = binding()
        let store = BindingStore(directory: fd) { grant }
        // An existing target prevents publication after the authorization decision.
        try Data().write(to: path)
        #expect(!store.commitIfCurrent(grant, binding: b, unexpired: { true }))
        try FileManager.default.removeItem(at: path)
        let restarted = BindingStore(directory: fd) { grant }
        #expect(!restarted.commitIfCurrent(grant, binding: b, unexpired: { true }))
        #expect(restarted.load() == nil)
        let next = SetupGrant(scope: scope, setupPeer: grant.setupPeer,
                              deskPeer: grant.deskPeer, transaction: Data(repeating: 7, count: 32))
        #expect(BindingStore(directory: fd) { next }.commitIfCurrent(next, binding: b, unexpired: { true }))
    }
}

@Test func bindingStoreRevokedDuringCommit() throws {
    try fixture { fd, _ in
        var live = true
        let store = BindingStore(directory: fd) {
            defer { live = false }
            return live ? grant : nil
        }
        let b = binding()
        #expect(!store.commitIfCurrent(grant, binding: b, unexpired: { true }))
        #expect(store.load() == nil)
        let restarted = BindingStore(directory: fd) { grant }
        #expect(!restarted.commitIfCurrent(grant, binding: b, unexpired: { true }))
    }
}

@Test func grantReadbackRequiresValidScope() throws {
    func scoped(_ owner: String) -> SetupGrant {
        let s = BrokerScope(installation: "i", generation: "g", owner: owner,
                            pairs: [.init(home: "h", employee: "e")])
        return SetupGrant(scope: s, setupPeer: grant.setupPeer, deskPeer: grant.deskPeer,
                          transaction: grant.transaction)
    }
    let approved = scoped("K"), invalid = scoped("\u{212A}")
    try #require(approved.scope.valid && !invalid.scope.valid)
    for changedAt in [1, 2] {
        try fixture { fd, _ in
            var count = 0
            let store = BindingStore(directory: fd) {
                count += 1
                return count == changedAt ? invalid : approved
            }
            let original = binding()
            let b = DeskBinding(scope: approved.scope, publicKey: original.publicKey,
                                wrapped: original.wrapped, peer: approved.deskPeer)
            #expect(!store.commitIfCurrent(approved, binding: b, unexpired: { true }))
            #expect(store.load() == nil)
        }
    }
}
