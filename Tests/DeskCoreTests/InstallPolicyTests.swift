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
        InstallDecision(service: s, setupPeer: a, deskPeer: b, deadline: .now + .seconds(60))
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

@Test func retirementOrder() throws {
    let end = ContinuousClock.now + .seconds(60)
    var clock = end - .seconds(1)
    func fresh() throws -> InstallDecision {
        try #require(InstallDecision(service: plan(), setupPeer: Data(repeating: 3, count: 20),
                                     deskPeer: Data(repeating: 1, count: 20),
                                     deadline: end, now: { clock }))
    }
    let other = try fresh()
    for fault in ["deny", "cancel", "expired", "duplicate", "lost", "sync", "late", "ok"] {
        clock = end - .seconds(1)
        let d = try fresh()
        if fault == "cancel" { d.cancel() }
        if fault == "expired" { clock = end }
        let ticket = d.respond(approved: fault != "deny")
        let started = !["deny", "cancel", "expired"].contains(fault)
        #expect((ticket != nil) == started)
        if let ticket {
            #expect(ticket.transaction == d.transaction)
            if fault == "duplicate" { #expect(d.respond(approved: true) == nil) }
            if fault == "lost" { d.cancel() }
            if fault == "late" { clock = end }
            #expect(ticket.finish(synced: fault != "sync") == (fault == "ok"))
            #expect(!ticket.finish(synced: true))
        }
        clock = end - .seconds(1)
        #expect(d.respond(approved: true) == nil)
    }
    #expect(other.respond(approved: true)?.finish(synced: true) == true)
}
