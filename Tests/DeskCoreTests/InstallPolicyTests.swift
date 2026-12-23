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
