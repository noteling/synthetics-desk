import Foundation
import CryptoKit
import Testing
@testable import DeskCore

@Test func clientChallengeChecks() throws {
    let key = P256.Signing.PrivateKey()
    let pub = key.publicKey.x963Representation
    let peer = Data(repeating: 4, count: 20)
    let scope = BrokerScope(installation: "i", generation: "g", owner: "o",
                            pairs: [.init(home: "h", employee: "e")])
    let binding = DeskBinding(scope: scope, publicKey: pub, wrapped: Data([7]), peer: peer)
    let bytes = try #require(BrokerOpen().begin(binding))
    func accepts(_ input: Data, _ hash: Data = Data(repeating: 4, count: 20),
                 _ publicKey: Data? = nil, blob: Data = Data([7]), policy: BrokerScope? = nil) -> Bool {
        let c = BrokerConnection.Challenge(publicKey: publicKey ?? pub, wrapped: blob, bytes: input)
        return c.matches(scope: policy ?? scope, desk: hash)
    }
    #expect(accepts(bytes))
    #expect(!accepts(bytes + [0]))
    #expect(!accepts(bytes.dropLast()))
    #expect(!accepts(bytes, Data(repeating: 5, count: 20)))
    #expect(!accepts(bytes, peer, P256.Signing.PrivateKey().publicKey.x963Representation))
    #expect(!accepts(bytes, blob: Data()))
    var altered = bytes
    altered[0] ^= 1
    #expect(!accepts(altered))
    altered = bytes
    altered[bytes.count - 1] ^= 1
    #expect(!accepts(altered))
    func forged(_ hash: Data, _ k: Data, _ policy: BrokerScope) -> Data {
        var data = Data("SyntheticsDesk.Open.v1\0".utf8) + Data(count: 32) + hash + k
        policy.appendFields(to: &data)
        return data
    }
    let bad = BrokerScope(installation: "i", generation: "g", owner: "", pairs: scope.pairs)
    #expect(!accepts(forged(peer, pub, bad), policy: bad))
    #expect(!accepts(forged(Data(), pub, scope), Data()))
    #expect(!accepts(forged(peer, Data(count: 65), scope), peer, Data(count: 65)))
}
