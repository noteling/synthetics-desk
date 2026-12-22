import Foundation
import CryptoKit
import Testing
@testable import DeskCore

@Test func connectionChecks() throws {
    enum Fault: CaseIterable {
        case none, beginPeer, beginScope, finishPeer, finishScope, beforePeer, beforeScope,
             afterPeer, afterScope, logoutPending, logoutBefore, logoutDuring, interrupted
    }
    let key = P256.Signing.PrivateKey()
    let scope = BrokerScope(installation: "i", generation: "g", owner: "K",
                            pairs: [.init(home: "h", employee: "e")])
    let other = BrokerScope(installation: "i", generation: "g", owner: "K", pairs: scope.pairs)
    let hash = Data(repeating: 1, count: 20)
    let b = DeskBinding(scope: scope, publicKey: key.publicKey.x963Representation,
                        wrapped: Data([2]), peer: hash)
    for fault in Fault.allCases {
        let epoch = BrokerEpoch()
        var policy = fault == .beginScope ? other : scope
        var peer = fault == .beginPeer ? Data(repeating: 2, count: 20) : hash
        let c = BrokerConnection(epoch: epoch, policy: { policy }, load: { b })
        let start = c.begin(peer: { peer })
        if fault == .beginPeer || fault == .beginScope {
            #expect(start == nil)
            policy = scope
            #expect(c.begin(peer: { hash }) == nil)
            continue
        }
        let challenge = try #require(start)
        #expect(challenge.publicKey == b.publicKey && challenge.wrapped == b.wrapped)
        let proof = try key.signature(for: challenge.bytes).derRepresentation
        if fault == .finishPeer { peer = Data() }
        if fault == .finishScope { policy = other }
        if fault == .logoutPending { epoch.revoke() }
        let opened = c.finish(proof: proof, peer: { peer })
        if [Fault.finishPeer, .finishScope, .logoutPending].contains(fault) {
            #expect(!opened)
            continue
        }
        #expect(opened)
        if fault == .beforePeer { peer = Data() }
        if fault == .beforeScope { policy = BrokerScope(installation: "i", generation: "g2", owner: "K", pairs: scope.pairs) }
        if fault == .logoutBefore { epoch.revoke() }
        var calls = 0
        let rows = c.history(employee: "e", peer: { peer }) { request, _ in
            calls += 1
            if fault == .afterPeer { peer = Data() }
            if fault == .afterScope { policy = other }
            if fault == .logoutDuring { epoch.revoke() }
            if fault == .interrupted { c.invalidate() }
            return Data(request.dropLast()) + Data(#","status":"ok","rows":[]}"#.utf8)
        }
        #expect(calls == ([Fault.beforePeer, .beforeScope, .logoutBefore].contains(fault) ? 0 : 1))
        #expect(rows == (fault == .none ? [] : nil))
        policy = scope
        if fault != .none {
            _ = c.history(employee: "e", peer: { hash }) { _, _ in
                Issue.record("resurrected"); return nil
            }
        }
    }
}
