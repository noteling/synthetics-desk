import Foundation
import Testing
import CryptoKit
@testable import DeskCore

private let setup = Data(repeating: 2, count: 20)
private let installer = Data(repeating: 1, count: 20)
private let desk = Data(repeating: 3, count: 20)
private let tx = Data(repeating: 4, count: 32)
private let scope = BrokerScope(installation: "i", generation: "g", owner: "K",
                                pairs: [.init(home: "h", employee: "e")])
private final class Fixture {
    let admin = NSObject(), client = NSObject()
    var time = ContinuousClock.now
    lazy var worker = WorkerBind(installer: admin, hash: installer, scope: scope,
                                 setup: setup, desk: desk, transaction: tx,
                                 deadline: time + .seconds(10), now: { [unowned self] in self.time })
    var reads = 0
    var staged = {}
    func start() throws -> Data {
        try #require(worker.propose(client) { setup })
    }
    func bind() throws -> TouchEnrollment {
        let nonce = try start()
        let bytes = try #require(worker.confirm(admin, echo: nonce) { installer })
        #expect(worker.current() == nil)
        let key = P256.Signing.PrivateKey()
        return try TouchEnrollment(wrapped: Data([1]), publicKey: key.publicKey.x963Representation,
                                   proof: key.signature(for: bytes).derRepresentation)
    }
}

@Test func workerBindSecondHop() throws {
    let f = Fixture(), g = Fixture()
    let n = try f.start(), other = try g.start()
    #expect(n.count == 32)
    #expect(n != other)
    #expect(f.worker.current() == nil)
    #expect(f.worker.confirm(f.admin, echo: other) { installer } == nil)
    #expect(f.worker.confirm(f.admin, echo: n) { installer } == nil)
}

@Test func workerBindReject() throws {
    for i in 0...9 {
        let f = Fixture(), w = f.worker
        switch i {
        case 0: #expect(w.propose(f.admin) { setup } == nil)
        case 1: #expect(w.propose(f.client) { desk } == nil)
        case 2: f.time += .seconds(10); #expect(w.propose(f.client) { setup } == nil)
        default:
            let n = try f.start()
            switch i {
            case 3: #expect(w.propose(NSObject()) { setup } == nil)
            case 4: #expect(w.confirm(NSObject(), echo: n) { installer } == nil)
            case 5: #expect(w.confirm(f.admin, echo: n) { desk } == nil)
            case 6: f.time += .seconds(10)
            case 7: w.invalidate()
            case 8: _ = try #require(w.confirm(f.admin, echo: n) { installer })
            default: #expect(w.confirm(f.admin, echo: Data()) { installer } == nil)
            }
            #expect(w.confirm(f.admin, echo: n) { installer } == nil)
        }
        #expect(w.propose(f.client) { setup } == nil)
    }
}

@Test func workerBindPublish() throws {
    for i in 0...6 {
        try scratchWorker { f, store, result in
            let w = f.worker
            switch i {
            case 1: f.time += .seconds(10)
            case 2: w.invalidate()
            case 3: f.staged = { w.invalidate() }
            case 4: f.staged = { [unowned f] in f.time += .seconds(10) }
            default: break
            }
            let request = w.stage(i == 5 ? NSObject() : f.client, peer: { i == 6 ? desk : setup },
                                  result: result, store: store)
            #expect((request != nil) == (i == 0))
            #expect((f.reads > 0) == ([0,3,4].contains(i)))
            #expect(w.stage(f.client, peer: { setup }, result: result, store: store) == nil)
            #expect(store.load() == nil)
        }
    }
}

@Test func workerBindBootstrap() {
    for i in 0...4 {
        let invalid = BrokerScope(installation: "", generation: "g", owner: "o", pairs: scope.pairs)
        let hash = i == 1 ? Data() : setup
        let worker = WorkerBind(installer: NSObject(), hash: i == 0 ? Data() : installer,
                                scope: i == 2 ? invalid : scope, setup: hash,
                                desk: i == 3 ? Data() : desk, transaction: i == 4 ? Data() : tx,
                                deadline: .now + .seconds(10))
        #expect(worker.propose(NSObject()) { hash } == nil)
    }
}

@Test func workerBindOriginalDeadline() throws {
    // Expire on entry to confirm, while begin generates the challenge,
    // or on entry to stage. Count samples to distinguish redundant gates.
    for expiredAt in [2, 4, 5] {
        let f = Fixture(), start = f.time
        var calls = 0
        f.worker = WorkerBind(installer: f.admin, hash: installer, scope: scope,
                              setup: setup, desk: desk, transaction: tx,
                              deadline: start + .seconds(10), now: {
            calls += 1
            return calls >= expiredAt ? start + .seconds(10) : start
        })
        if expiredAt == 5 {
            let result = try f.bind()
            let store = BindingStore(directory: -1, authorizePublication: { _, _ in false }) { Issue.record("unexpected store access"); return nil }
            #expect(f.worker.stage(f.client, peer: { setup }, result: result, store: store) == nil)
        } else {
            let nonce = try f.start()
            #expect(f.worker.confirm(f.admin, echo: nonce) { installer } == nil)
        }
        #expect(calls == expiredAt)
    }
}

private func scratchWorker(_ body: (Fixture, BindingStore, TouchEnrollment) throws -> Void) throws {
    let dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("worker-" + UUID().uuidString)
    try #require(mkdir(dir.path, 0o700) == 0)
    defer { try? FileManager.default.removeItem(at: dir) }
    try #require(chmod(dir.path, 0o700) == 0)
    let fd = open(dir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    try #require(fd >= 0)
    defer { close(fd) }
    let f = Fixture(), result = try f.bind()
    let store = BindingStore(directory: fd, authorizePublication: { _, _ in
        Issue.record("synchronous authorization")
        return false
    }) { [weak f] in
        guard let f else { return nil }
        let snapshot = f.worker.current()
        f.reads += 1
        f.staged()
        return snapshot
    }
    try body(f, store, result)
    #expect(f.worker.current() == nil)
    let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
    #expect(!files.contains { $0.hasPrefix("pending-") })
}

@Test func workerSuspendsUntilApproval() throws {
    for i in 0...10 {
        try scratchWorker { f, store, result in
            let w = f.worker
            let request = try #require(w.stage(f.client, peer: { setup }, result: result, store: store))
            #expect(request.grant == SetupGrant(scope: scope, setupPeer: setup, deskPeer: desk, transaction: tx))
            #expect(request.publicKey == result.publicKey)
            #expect(store.load() == nil)
            switch i {
            case 1: w.invalidate()
            case 2: f.time += .seconds(10)
            case 3: #expect(w.propose(f.client) { setup } == nil)
            case 4: #expect(w.confirm(f.admin, echo: tx) { installer } == nil)
            case 5: #expect(w.stage(f.client, peer: { setup }, result: result, store: store) == nil)
            default: break
            }
            // Kelvin sign compares equal in Swift but violates ASCII scope.
            let reply = i == 10 ? BrokerScope(installation: "i", generation: "g", owner: "K", pairs: scope.pairs) : scope
            let grant = SetupGrant(scope: reply, setupPeer: setup, deskPeer: desk,
                                   transaction: i == 8 ? Data(repeating: 5, count: 32) : tx)
            let key = i == 9 ? P256.Signing.PrivateKey().publicKey.x963Representation : result.publicKey
            let before = f.reads
            let ok = w.approve(i == 6 ? NSObject() : f.admin, peer: { i == 7 ? desk : installer },
                               grant: grant, publicKey: key)
            #expect(ok == (i == 0))
            #expect((f.reads > before) == (i == 0))
            #expect(!w.approve(f.admin, peer: { installer }, grant: request.grant, publicKey: result.publicKey))
            #expect(store.load()?.publicKey == (i == 0 ? result.publicKey : nil))
        }
    }
}

@Test func workerCancelAfterResumeSnapshot() throws {
    for expire in [false, true] {
        try scratchWorker { f, store, result in
            let w = f.worker
            let request = try #require(w.stage(f.client, peer: { setup }, result: result, store: store))
            let before = f.reads
            // The store has a live snapshot, but cancellation wins before rename.
            f.staged = { [unowned f] in
                if expire { f.time += .seconds(10) } else { w.invalidate() }
            }
            #expect(!w.approve(f.admin, peer: { installer }, grant: request.grant, publicKey: request.publicKey))
            #expect(f.reads > before)
            #expect(store.load() == nil)
        }
    }
}
