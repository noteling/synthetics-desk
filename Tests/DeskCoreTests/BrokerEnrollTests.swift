import Foundation
import CryptoKit
import Testing
@testable import DeskCore

private let setup = Data(repeating: 2, count: 20)
private let desk = Data(repeating: 3, count: 20)
private let tx = Data(repeating: 4, count: 32)
private func grant(_ transaction: Data = tx, _ a: Data = setup, _ b: Data = desk,
                   owner: String = "o") -> SetupGrant {
    SetupGrant(scope: .init(installation: "i", generation: "g", owner: owner,
                            pairs: [.init(home: "h", employee: "e")]),
               setupPeer: a, deskPeer: b, transaction: transaction)
}
private final class Store: EnrollmentStore {
    var binding: DeskBinding?
    var calls = 0
    func commitIfCurrent(_ value: SetupGrant, binding: DeskBinding, unexpired: () -> Bool) -> Bool {
        calls += 1
        guard value == grant(), self.binding == nil, unexpired() else { return false }
        self.binding = binding
        return true
    }
}
private func sign(_ bytes: Data, wrong: Bool = false, blob: Data = Data([9])) throws -> TouchEnrollment {
    let key = P256.Signing.PrivateKey()
    return TouchEnrollment(wrapped: blob, publicKey: key.publicKey.x963Representation,
                           proof: try (wrong ? P256.Signing.PrivateKey() : key).signature(for: bytes).derRepresentation)
}

@Test func brokerEnrollCommit() throws {
    let s = Store(), a = BrokerEnroll(), b = BrokerEnroll()
    let first = try #require(a.begin(grant())), second = try #require(b.begin(grant()))
    #expect(first != second)
    let result = try sign(first)
    #expect(a.finish(grant(), result: result, store: s))
    #expect(!a.finish(grant(), result: result, store: s))
    #expect(!b.finish(grant(), result: try sign(second), store: s))
    #expect(!b.finish(grant(), result: try sign(second), store: s))
    #expect(s.calls == 2)
    #expect(s.binding == DeskBinding(scope: grant().scope, publicKey: result.publicKey,
                                     wrapped: result.wrapped, peer: desk))
}

@Test func brokerEnrollReject() throws {
    let s = Store()
    for i in 0...7 {
        var t = ContinuousClock.now
        let a = BrokerEnroll(now: { t })
        let bytes = try #require(a.begin(grant()))
        var current: SetupGrant? = grant()
        var result = try sign(bytes)
        switch i {
        case 0: current = nil
        case 1: current = grant(Data(repeating: 5, count: 32))
        case 2: result = try sign(bytes, wrong: true)
        case 3: result = try sign(bytes, blob: Data())
        case 4: t += .seconds(60)
        case 5: a.invalidate()
        case 6: #expect(a.begin(grant()) == nil)
        default: result = try sign(bytes + Data([0]))
        }
        #expect(!a.finish(current, result: result, store: s))
        #expect(!a.finish(grant(), result: try sign(bytes), store: s))
        #expect(a.begin(grant()) == nil)
    }
    #expect(s.calls == 0)
}

@Test func brokerEnrollEncoding() throws {
    let bytes = try #require(BrokerEnroll().begin(grant()))
    let domain = Data("SyntheticsDesk.Enroll.v1\0".utf8)
    #expect(bytes.starts(with: domain))
    let fields = Data([0,1,105,0,1,103,0,1,111,0,1,104,0,1,101])
    #expect(bytes.dropFirst(domain.count + 32) == setup + desk + tx + fields)
    for invalid in [grant(Data()), grant(tx, Data()), grant(tx, setup, Data()), grant(owner: "")] {
        #expect(BrokerEnroll().begin(invalid) == nil)
    }
}
