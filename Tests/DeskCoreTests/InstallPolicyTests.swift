import Foundation
import Testing
import HistoryTransport
@testable import DeskCore

private func plan(_ state: String = "/state", uid: uid_t = 500) -> BrokerService {
    let scope = BrokerScope(installation: "i", generation: "g", owner: "o",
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
            #expect(worker.deadline == end)
            #expect(worker.transaction == ticket.transaction)
            #expect(worker.setupPeer == setup && worker.deskPeer == desk)
            #expect(worker.scope == plan().scope)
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
