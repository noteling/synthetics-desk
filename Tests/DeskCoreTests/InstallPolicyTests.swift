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

@Test func installPolicyRoundTrip() throws {
    let input = plan()
    let files = try #require(InstallPolicy(input))
    let service = try #require(BrokerPolicy.decode(files.broker, real: 500, effective: 500))
    #expect(service.state == input.state)
    #expect(service.desk.hashes == input.desk.hashes)
    #expect(service.consumer.executable == "/child")
    #expect(service.scope == input.scope)
    #expect(HistoryAssignment.decode(files.consumer) == input.scope)
    #expect(files.matches(broker: files.broker, consumer: files.consumer))
}

@Test func installPolicyRejects() {
    #expect(InstallPolicy(plan(uid: 501)) == nil)
    #expect(InstallPolicy(plan("/../state")) == nil)
    #expect(InstallPolicy(plan("/desk")) == nil)
    #expect(InstallPolicy(plan("/child")) == nil)
}

@Test func installPolicyReadback() throws {
    let files = try #require(InstallPolicy(plan()))
    for changed in [plan("/other"), plan(uid: 502)] {
        let other = try #require(InstallPolicy(changed))
        #expect(!files.matches(broker: other.broker, consumer: files.consumer))
    }
    #expect(!files.matches(broker: files.broker, consumer: files.consumer + Data([10])))
}

@Test func retirementInputs() throws {
    let desk = Data(repeating: 1, count: 20)
    let setup = Data(repeating: 3, count: 20)
    func make(_ s: BrokerService, _ a: Data, _ b: Data) -> InstallDecision? {
        InstallDecision(connection: NSObject(), service: s, setupPeer: a, deskPeer: b, deadline: .now + .seconds(60))
    }
    #expect(make(plan("/desk"), setup, desk) == nil)
    #expect(make(plan(), Data(), desk) == nil)
    #expect(make(plan(), desk, desk) == nil)
    #expect(make(plan(), Data(repeating: 2, count: 20), desk) == nil)
    #expect(make(plan(), setup, setup) == nil)
    let first = try #require(make(plan(), setup, desk))
    let second = try #require(make(plan(), setup, desk))
    #expect(first.transaction.count == 32)
    #expect(first.transaction != second.transaction)
    #expect(first.service.scope == plan().scope)
    #expect(first.setupPeer == setup && first.deskPeer == desk)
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

@Test func retirementOrder() throws {
    try retirementFixture { fd, _ in try order(fd) }
}

private func order(_ fd: Int32) throws {
    let end = ContinuousClock.now + .seconds(60)
    var clock = end - .seconds(1)
    func fresh() throws -> InstallDecision {
        try #require(InstallDecision(connection: NSObject(), service: plan(), setupPeer: Data(repeating: 3, count: 20),
                                     deskPeer: Data(repeating: 1, count: 20),
                                     deadline: end, now: { clock }))
    }
    let other = try fresh()
    for fault in ["deny", "cancel", "expired", "duplicate", "lost", "sync", "crossed", "late", "ok"] {
        clock = end - .seconds(1)
        let d = try fresh()
        if fault == "cancel" { d.cancel() }
        if fault == "expired" { clock = end }
        let ticket = d.respond(approved: fault != "deny")
        let started = !["deny", "cancel", "expired"].contains(fault)
        #expect((ticket != nil) == started)
        if let ticket {
            #expect(ticket.transaction == d.transaction)
            let record = try #require(RetirementRecord.persist(ticket.transaction, in: fd))
            let crossed = try #require(RetirementRecord.persist(try fresh().transaction, in: fd))
            if fault == "duplicate" { #expect(d.respond(approved: true) == nil) }
            if fault == "lost" { d.cancel() }
            if fault == "late" { clock = end }
            #expect((ticket.finish(fault == "sync" ? nil : fault == "crossed" ? crossed : record) != nil) == (fault == "ok"))
            #expect(ticket.finish(record) == nil)
        }
        clock = end - .seconds(1)
        #expect(d.respond(approved: true) == nil)
    }
    let proof = try #require(RetirementRecord.persist(other.transaction, in: fd))
    #expect(other.respond(approved: true)?.finish(proof) != nil)
}

@Test func retirementStorage() throws {
    try retirementFixture { fd, url in
        func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: url.path) }
        let tx = Data(repeating: 9, count: 32)
        #expect(RetirementRecord.persist(Data(), in: fd) == nil)
        try #require(fchmod(fd, 0o750) == 0)
        #expect(RetirementRecord.persist(tx, in: fd) == nil)
        #expect(try names().isEmpty)
        try #require(fchmod(fd, 0o700) == 0)
        for fail in [1, 2] {
            var calls = [Int32]()
            let id = Data(repeating: UInt8(fail), count: 32)
            let result = RetirementRecord.persist(id, in: fd) {
                calls.append($0)
                return calls.count != fail
            }
            #expect(result == nil)
            #expect(calls.count == fail)
            #expect(calls.first != fd)
            if fail == 2 { #expect(calls.last == fd) }
            #expect(RetirementRecord.persist(id, in: fd) == nil)
        }
        #expect(RetirementRecord.persist(tx, in: fd) != nil)
        #expect(RetirementRecord.persist(tx, in: fd) == nil)
        #expect(try names().count == 3)
    }
}

@Test func retirementHandoff() throws {
    try retirementFixture { fd, _ in
        let end = ContinuousClock.now + .seconds(60)
        let setup = Data(repeating: 3, count: 20)
        let desk = Data(repeating: 1, count: 20)
        let nonce = Data(repeating: 4, count: 32)
        for fault in ["cancel", "late", "other", "hash", "size", "repeat", "timeout", "disconnect", "ok"] {
            var clock = end - .seconds(1)
            let connection = NSObject()
            let decision = try #require(InstallDecision(connection: connection, service: plan(),
                setupPeer: setup, deskPeer: desk, deadline: end, now: { clock }))
            let ticket = try #require(decision.respond(approved: true))
            let record = try #require(RetirementRecord.persist(ticket.transaction, in: fd))
            let worker = try #require(ticket.finish(record))
            let fields = try #require(worker.bindWorker(NSObject(), verified: Data(repeating: 4, count: 20)))
            #expect(fields.deadline == end)
            #expect(fields.transaction == ticket.transaction)
            #expect(fields.setupPeer == setup && fields.deskPeer == desk)
            #expect(fields.scope == plan().scope)
            #expect(!worker.confirmed)
            if fault == "cancel" { decision.cancel() }
            if fault == "late" { clock = end }
            let echo = worker.echo(fault == "other" ? NSObject() : connection,
                                   verified: fault == "hash" ? desk : setup,
                                   nonce: fault == "size" ? Data() : nonce)
            let valid = ["repeat", "timeout", "disconnect", "ok"].contains(fault)
            #expect(echo == (valid ? nonce : nil))
            #expect(worker.confirmed == valid)
            if !valid || fault == "repeat" {
                #expect(worker.echo(connection, verified: setup, nonce: nonce) == nil)
            }
            if fault == "timeout" { clock = end }
            if fault == "disconnect" { decision.cancel() }
            #expect(worker.confirmed == (fault == "ok"))
            #expect(ticket.finish(record) == nil)
            #expect(!worker.confirmed)
        }
    }
}

@Test func installerPublication() throws {
    try retirementFixture { fd, url in
        let service = plan(owner: "K")
        var previous: PublicationIntent.Receipt?
        for fault in ["unbound","alias","nil","size","setup","desk","consumer","expired","duplicate",
                      "early","channel","slice","grant","scope","key","late","again","file","dir","cancel",
                      "timeout","cross","otherDirectory","ok"] {
            let client = NSObject(), worker = NSObject()
            let end = ContinuousClock.now + .seconds(10)
            var time = end - .seconds(1)
            func hash(_ n: UInt8) -> Data { Data(repeating: n, count: 20) }
            let d = try #require(InstallDecision(connection: client, service: service, setupPeer: hash(3),
                                                deskPeer: hash(1), deadline: end, now: { time }))
            let ticket = try #require(d.respond(approved: true))
            let borrowed = dup(fd)
            try #require(borrowed >= 0)
            defer { close(borrowed) }
            let b = try #require(ticket.finish(RetirementRecord.persist(ticket.transaction, in: borrowed)))
            func echo() -> Data? { b.echo(client, verified: hash(3), nonce: d.transaction) }
            if fault == "unbound" { #expect(echo() == nil) }
            if fault == "expired" { time = end }
            let bad = ["setup": hash(3), "desk": hash(1), "consumer": hash(2), "size": Data()]
            let bound = b.bindWorker(fault == "alias" ? client : worker,
                                     verified: fault == "nil" ? nil : bad[fault] ?? hash(4))
            if bad[fault] != nil || ["unbound","alias","nil","expired"].contains(fault) {
                #expect(bound == nil)
                time = end - .seconds(1)
                #expect(b.bindWorker(worker, verified: hash(4)) == nil)
                continue
            }
            try #require(bound != nil)
            let key = P256.Signing.PrivateKey().publicKey.x963Representation
            // Kelvin sign is equal under Swift normalization but not valid ASCII.
            let scope = fault == "scope" ? plan(owner: "K").scope : service.scope
            let grant = SetupGrant(scope: scope, setupPeer: hash(3), deskPeer: hash(1),
                                   transaction: fault == "grant" ? Data() : d.transaction)
            func prepare() -> InstallDecision.Publication? {
                b.prepare(fault == "channel" ? NSObject() : worker, verified: fault == "slice" ? hash(5) : hash(4),
                          grant: grant, publicKey: fault == "key" ? Data(repeating: 0, count: 65) : key)
            }
            if fault == "duplicate" { #expect(b.bindWorker(worker, verified: hash(4)) == nil) }
            if fault == "early" { #expect(prepare() == nil) }
            if ["duplicate","early"].contains(fault) { #expect(echo() == nil); continue }
            try #require(echo() != nil)
            if fault == "late" { time = end }
            let pending = prepare()
            if ["channel","slice","grant","scope","key","late"].contains(fault) {
                #expect(pending == nil)
                time = end - .seconds(1)
                #expect(b.prepare(worker, verified: hash(4), grant: SetupGrant(scope: service.scope,
                    setupPeer: hash(3), deskPeer: hash(1), transaction: d.transaction), publicKey: key) == nil)
                continue
            }
            let p = try #require(pending)
            if fault == "otherDirectory" {
                try retirementFixture { other, path in
                    // Same descriptor number as retirement, different directory.
                    try #require(dup2(other, borrowed) == borrowed)
                    let receipt = p.intent.persist(in: borrowed)
                    #expect(receipt == nil)
                    #expect(!FileManager.default.fileExists(atPath: path.appendingPathComponent(p.intent.name).path))
                    #expect(p.finish(receipt) == nil)
                }
                continue
            }
            if fault == "again" { #expect(prepare() == nil) }
            var calls = [Int32]()
            let receipt = p.intent.persist(in: fd) { file in
                calls.append(file)
                return fault != (file == fd ? "dir" : "file")
            }
            #expect(calls.count == (fault == "file" ? 1 : 2))
            #expect((receipt == nil) == ["file","dir"].contains(fault))
            #expect(p.intent.persist(in: fd) == nil)
            if fault == "cancel" { d.cancel() }
            if fault == "timeout" { time = end }
            let approval = p.finish(fault == "cross" ? previous : receipt)
            #expect((approval != nil) == (fault == "ok"))
            time = end - .seconds(1)
            #expect(p.finish(receipt) == nil)
            if let approval {
                let same = approval.channel === worker
                #expect(same)
                #expect(approval.publicKey == key && approval.grant == grant)
                let bytes = try Data(contentsOf: url.appendingPathComponent(p.intent.name))
                let json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
                #expect(Set(json.keys) == ["version","scope","transaction","setupPeer","deskPeer","workerPeer","publicKey"])
                #expect(json["publicKey"] as? String == key.base64EncodedString())
                #expect(json["transaction"] as? String == d.transaction.base64EncodedString())
            }
            if let receipt { previous = receipt }
        }
    }
}

@Test func installerToWorker() throws {
    try retirementFixture { fd, _ in
        try retirementFixture { state, _ in
            for fault in ["lost","invalidate","ok"] {
                let client = NSObject(), channel = NSObject(), admin = NSObject(), app = NSObject()
                func hash(_ n: UInt8) -> Data { Data(repeating: n, count: 20) }
                let d = try #require(InstallDecision(connection: client, service: plan(), setupPeer: hash(3),
                                                    deskPeer: hash(1), deadline: .now + .seconds(60)))
                let ticket = try #require(d.respond(approved: true))
                let b = try #require(ticket.finish(RetirementRecord.persist(ticket.transaction, in: fd)))
                let f = try #require(b.bindWorker(channel, verified: hash(4)))
                let w = WorkerBind(installer: admin, hash: hash(5), scope: f.scope, setup: f.setupPeer,
                                   desk: f.deskPeer, transaction: f.transaction, deadline: f.deadline)
                let n = try #require(w.propose(app) { hash(3) })
                let echo = try #require(b.echo(client, verified: hash(3), nonce: n))
                let bytes = try #require(w.confirm(admin, echo: echo) { hash(5) })
                let key = P256.Signing.PrivateKey()
                let result = try TouchEnrollment(wrapped: Data([1]), publicKey: key.publicKey.x963Representation,
                                                 proof: key.signature(for: bytes).derRepresentation)
                let store = BindingStore(directory: state, authorizePublication: { _, _ in false }, current: w.current)
                let r = try #require(w.stage(app, peer: { hash(3) }, result: result, store: store))
                let p = try #require(b.prepare(channel, verified: hash(4), grant: r.grant, publicKey: r.publicKey))
                let a = try #require(p.finish(p.intent.persist(in: fd)))
                #expect(store.load() == nil)
                if fault != "ok" { w.invalidate() }
                if fault != "lost" {
                    let ok = w.approve(admin, peer: { hash(5) }, grant: a.grant, publicKey: a.publicKey)
                    #expect(ok == (fault == "ok"))
                }
                #expect(store.load()?.publicKey == (fault == "ok" ? result.publicKey : nil))
            }
        }
    }
}

@Test func generationFence() throws {
    for fault in ["lateWorker", "equivalent", "lostAck", "falseAfterRename", "partialIntent", "unsafe", "missing"] {
        try retirementFixture { fd, installer in
            try retirementFixture { state, worker in
                let client = NSObject(), channel = NSObject()
                func hash(_ n: UInt8) -> Data { Data(repeating: n, count: 20) }
                func decision(_ service: BrokerService) throws -> InstallDecision {
                    try #require(InstallDecision(connection: client, service: service, setupPeer: hash(3),
                                                 deskPeer: hash(1), deadline: .now + .seconds(60)))
                }
                let d = try decision(plan())
                let ticket = try #require(d.respond(approved: true))
                let b = try #require(ticket.finish(ticket.request.persist(in: fd)))
                let f = try #require(b.bindWorker(channel, verified: hash(4)))
                _ = try #require(b.echo(client, verified: hash(3), nonce: Data(count: 32)))
                let grant = SetupGrant(scope: f.scope, setupPeer: f.setupPeer, deskPeer: f.deskPeer,
                                       transaction: f.transaction)
                let key = P256.Signing.PrivateKey().publicKey.x963Representation
                let binding = DeskBinding(scope: f.scope, publicKey: key, wrapped: Data([1]), peer: f.deskPeer)
                if fault == "equivalent" {
                    let other = SetupGrant(scope: f.scope, setupPeer: f.setupPeer, deskPeer: f.deskPeer,
                                           transaction: Data(count: 32))
                    try #require(other != grant)
                    let old = BindingStore(directory: state, authorizePublication: { _, _ in true }) { other }
                    try #require(old.commitIfCurrent(other, binding: binding, unexpired: { true }))
                }
                let store = BindingStore(directory: state, authorizePublication: { _, _ in false }) { grant }
                let staged = try #require(store.stage(grant, binding: binding, unexpired: { true }))
                let p = try #require(b.prepare(channel, verified: hash(4), grant: grant, publicKey: key))
                func restart() throws {
                    let fresh = open(installer.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    try #require(fresh >= 0)
                    defer { close(fresh) }
                    let retry = try #require(try decision(plan()).respond(approved: true))
                    #expect(retry.request.persist(in: fresh) == nil, "generation reused: \(fault)")
                }
                if fault == "partialIntent" {
                    try Data([123]).write(to: installer.appendingPathComponent(p.intent.name))
                    #expect(p.finish(p.intent.persist(in: fd)) == nil)
                    staged.discard()
                } else {
                    _ = try #require(p.finish(p.intent.persist(in: fd)))
                    if fault == "lateWorker" {
                        // Coordinator timed out; worker's deadline and authority still live.
                        d.cancel()
                        #expect(store.load() == nil)
                        try restart()
                    }
                    if fault == "missing" {
                        staged.discard()
                    } else {
                        let reply = staged.resume(unexpired: { true }) { rename in
                            let published = rename()
                            #expect(published == (fault != "equivalent"))
                            return fault == "falseAfterRename" ? false : published
                        }
                        #expect(reply == (fault != "falseAfterRename" && fault != "equivalent"))
                        // Drop the reply even on success. Matching bytes prove no provenance.
                        #expect(store.load() == binding)
                        if fault == "unsafe" {
                            try #require(chmod(worker.appendingPathComponent("binding").path, 0o644) == 0)
                        }
                    }
                }
                #expect((store.load() == nil) == ["missing", "unsafe", "partialIntent"].contains(fault))
                try restart()
            }
        }
    }
}
