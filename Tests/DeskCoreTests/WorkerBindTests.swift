import Foundation
import Testing
import CryptoKit
@testable import DeskCore

private let setup = Data(repeating: 2, count: 20)
private let installer = Data(repeating: 1, count: 20)
private let desk = Data(repeating: 3, count: 20)
private let tx = Data(repeating: 4, count: 32)
private let scope = BrokerScope(installation: "i", generation: "g", owner: "o",
                                pairs: [.init(home: "h", employee: "e")])
private final class Fixture: EnrollmentStore {
    let admin = NSObject(), client = NSObject()
    var time = ContinuousClock.now
    lazy var worker = WorkerBind(installer: admin, hash: installer, scope: scope,
                                 setup: setup, desk: desk, transaction: tx,
                                 deadline: time + .seconds(10), now: { [unowned self] in self.time })
    var commits = 0
    var staged = {}
    func commitIfCurrent(_ grant: SetupGrant, binding: DeskBinding, unexpired: () -> Bool) -> Bool {
        commits += 1
        #expect(grant == SetupGrant(scope: scope, setupPeer: setup, deskPeer: desk, transaction: tx))
        #expect(worker.current() == grant)
        staged()
        return worker.current() == grant && unexpired()
    }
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
        let f = Fixture(), w = f.worker
        let result = try f.bind()
        switch i {
        case 1: f.time += .seconds(10)
        case 2: w.invalidate()
        case 3: f.staged = { w.invalidate() }
        case 4: f.staged = { [unowned f] in f.time += .seconds(10) }
        default: break
        }
        let ok = w.finish(i == 5 ? NSObject() : f.client, peer: { i == 6 ? desk : setup },
                          result: result, store: f)
        #expect(ok == (i == 0))
        #expect(w.current() == nil)
        #expect(!w.finish(f.client, peer: { setup }, result: result, store: f))
        #expect(f.commits == ([0,3,4].contains(i) ? 1 : 0))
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
    // or on entry to finish. Count samples to distinguish redundant gates.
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
            #expect(!f.worker.finish(f.client, peer: { setup }, result: result, store: f))
        } else {
            let nonce = try f.start()
            #expect(f.worker.confirm(f.admin, echo: nonce) { installer } == nil)
        }
        #expect(calls == expiredAt)
        #expect(f.commits == 0)
    }
}
