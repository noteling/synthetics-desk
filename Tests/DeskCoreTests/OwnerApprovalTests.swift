import CryptoKit
import Foundation
import Testing
import HistoryTransport
@testable import DeskCore

private func plan(_ state: String = "/state", uid: uid_t = 500, owner: String = "o") -> BrokerService {
    let scope = BrokerScope(installation: "i", generation: "g", owner: owner,
                            pairs: [.init(home: "a", employee: "b")])
    return BrokerService(scope: scope,
                         desk: PeerPin(uid: 501, executable: "/desk", hashes: [Data(repeating: 1, count: 20)]),
                         consumer: PeerPin(uid: uid, executable: "/child", hashes: [Data(repeating: 2, count: 20)]),
                         state: state)
}
private func retirementFixture(_ body: (Int32, URL) throws -> Void) throws {
    let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("installer-" + UUID().uuidString)
    try #require(mkdir(url.path, 0o700) == 0)
    defer { try? FileManager.default.removeItem(at: url) }
    try #require(chmod(url.path, 0o700) == 0)
    let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    try #require(fd >= 0)
    defer { close(fd) }
    try body(fd, url)
}

@Test func ownerApproval() throws {
    try retirementFixture { fd, _ in
        let key = P256.Signing.PrivateKey().publicKey.x963Representation
        let other = P256.Signing.PrivateKey().publicKey.x963Representation
        let client = NSObject(), worker = NSObject()
        let setup = Data(repeating: 3, count: 20), desk = Data(repeating: 1, count: 20)
        let slice = Data(repeating: 4, count: 20)
        let end = ContinuousClock.now + .seconds(30)
        var now = end - .seconds(10)
        func make() throws -> InstallDecision {
            try #require(InstallDecision(connection: client, service: plan(), setupPeer: setup,
                                         deskPeer: desk, deadline: end, now: { now }))
        }
        let old = try #require(OwnerApproval(try make(), key))
        for mode in ["invalid", "decline", "stale", "expired", "repeat", "alias", "cancel", "key", "grant", "ok"] {
            now = end - .seconds(10)
            let d = try make()
            let request = OwnerApproval(d, mode == "invalid" ? Data(repeating: 0, count: 65) : key)
            if mode == "invalid" {
                #expect(request == nil)
                #expect(d.respond(approved: true) == nil)
                continue
            }
            let a = try #require(request)
            let g = SetupGrant(scope: plan().scope, setupPeer: setup, deskPeer: desk, transaction: d.transaction)
            #expect(a.grant == g && a.publicKey == key)
            if mode == "expired" { now = end }
            if mode == "cancel" { d.cancel() }
            let ticket = a.accept(mode == "decline" ? nil : mode == "stale" ? old : a)
            if ["decline", "stale", "expired", "cancel"].contains(mode) {
                #expect(ticket == nil, "reject \(mode)")
                #expect(a.accept(a) == nil)
                continue
            }
            let t = try #require(ticket)
            if mode == "repeat" {
                #expect(a.accept(a) == nil)
                #expect(t.finish(RetirementRecord.persist(t.transaction, in: fd)) == nil)
                continue
            }
            let b = try #require(t.finish(RetirementRecord.persist(t.transaction, in: fd)))
            try #require(b.bindWorker(worker, verified: slice) != nil)
            try #require(b.echo(client, verified: setup, nonce: d.transaction) != nil)
            let sender = try #require(mode == "alias" ? OwnerApproval(d, key) : a)
            let p = sender.prepare(b, worker, verified: slice, grant: mode == "grant" ? old.grant : g,
                              publicKey: mode == "key" ? other : key)
            #expect((p != nil) == (mode == "ok"), "publish \(mode)")
            if let p {
                let r = p.intent.persist(in: fd)
                try #require(p.finish(r) != nil)
                #expect(p.finish(r) == nil)
            }
            #expect(a.prepare(b, worker, verified: slice, grant: g, publicKey: key) == nil)
        }
    }
}
