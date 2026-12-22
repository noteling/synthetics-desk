import Foundation
import Testing
import CryptoKit
import XPC
@testable import DeskCore

@Test func deskRoute() throws {
    let key = P256.Signing.PrivateKey()
    let scope = BrokerScope(installation: "i", generation: "g", owner: "o",
                            pairs: [.init(home: "h", employee: "e")])
    let hash = Data(repeating: 1, count: 20)
    let binding = DeskBinding(scope: scope, publicKey: key.publicKey.x963Representation,
                              wrapped: Data([1]), peer: hash)
    let epoch = BrokerEpoch()
    func make() -> BrokerConnection {
        BrokerConnection(epoch: epoch, policy: { scope }, load: { binding })
    }
    func send(_ c: BrokerConnection, _ op: UInt64, _ data: Data? = nil,
              pinned: Bool = true) -> DeskResponse? {
        let m = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_uint64(m, "op", op)
        if let data {
            data.withUnsafeBytes { xpc_dictionary_set_data(m, "value", $0.baseAddress!, $0.count) }
        }
        return c.route(m, peer: { pinned ? hash : nil }) { request, _ in
            Data(request.dropLast()) + Data(#","status":"ok","rows":[]}"#.utf8)
        }
    }
    func open() throws -> BrokerConnection {
        let c = make()
        guard case let .challenge(challenge) = send(c, 1) else {
            Issue.record("challenge missing"); return c
        }
        let proof = try key.signature(for: challenge.bytes).derRepresentation
        #expect(send(c, 2, proof) == .opened)
        return c
    }
    let employee = Data("e".utf8)
    let sibling = try open()
    #expect(send(sibling, 3, employee) == .rows([]))
    #expect(send(make(), 4) == nil)
    let pending = make()
    #expect(send(pending, 1) != nil)
    #expect(send(pending, 4) == nil)
    let malformed = try open()
    #expect(send(malformed, 9) == nil)
    #expect(send(malformed, 3, employee) == nil)
    let detached = try open()
    #expect(send(detached, 4, pinned: false) == nil)
    #expect(send(detached, 3, employee) == nil)
    #expect(!epoch.revoked)
    let owner = try open()
    #expect(send(owner, 4) == .loggedOut)
    #expect(epoch.revoked)
    #expect(send(sibling, 3, employee) == nil)
}
