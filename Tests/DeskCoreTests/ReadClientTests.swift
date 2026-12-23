import CryptoKit
import Foundation
import Testing
@testable import DeskCore

@MainActor
private final class Script {
    let scope = BrokerScope(installation: "i", generation: "g", owner: "o",
                            pairs: [.init(home: "h", employee: "K")])
    let peer = Data(count: 20)
    let rows = [HistoryRow(direction: "owner", text: "hello")]
    var requests = [DeskRequest]()
    var touches = 0
    var closes = 0
    var time = ContinuousClock.now
    var interrupt: DeskRequest?
    var stopSigning = false
    var reject = false
    var invalid = false
    var delay = Duration.zero
    var missingLogout = false
    lazy var client: ReadClient = ReadClient(scope: scope, desk: peer, call: { [unowned self] request in
        self.requests.append(request)
        if request == self.interrupt { self.client.stop() }
        switch request {
        case .begin:
            let pub = P256.Signing.PrivateKey().publicKey.x963Representation
            let binding = DeskBinding(scope: self.scope, publicKey: pub, wrapped: Data([1]), peer: self.peer)
            let bytes = BrokerOpen().begin(binding)!
            return .challenge(.init(publicKey: pub, wrapped: binding.wrapped,
                                    bytes: self.invalid ? Data() : bytes))
        case .finish: return .opened
        case .history: return .rows(self.rows)
        case .logoutAll: return self.missingLogout ? nil : .loggedOut
        }
    }, sign: { [unowned self] _ in
        self.touches += 1
        if self.stopSigning { self.client.stop() }
        self.time += self.delay
        return self.reject ? nil : Data([1])
    }, close: { [unowned self] in self.closes += 1 }, now: { [unowned self] in self.time })
}

@Test @MainActor func readClient() async {
    let s = Script()
    await s.client.open()
    await s.client.read("K")
    #expect(s.client.rows == s.rows)
    #expect(s.client.employee == "K")
    let acknowledged = await s.client.logoutAll()
    #expect(acknowledged)
    #expect(s.client.rows == nil && s.client.employee == nil)
    #expect(s.closes == 1)
    await s.client.open()
    #expect(s.requests == [.begin, .finish(Data([1])), .history("K"), .logoutAll])

    let early = Script()
    await early.client.read("K")
    #expect(early.requests.isEmpty)
    let unknown = Script()
    await unknown.client.open()
    await unknown.client.read("K")
    #expect(unknown.requests.count == 2)
    let missing = Script()
    missing.missingLogout = true
    await missing.client.open()
    let confirmed = await missing.client.logoutAll()
    #expect(!confirmed && missing.closes == 1)

    for n in 0...5 {
        let bad = Script()
        switch n {
        case 0: bad.invalid = true
        case 1: bad.interrupt = .begin
        case 2: bad.stopSigning = true
        case 3: bad.reject = true
        case 4: bad.delay = .seconds(60)
        default: bad.interrupt = .finish(Data([1]))
        }
        await bad.client.open()
        await bad.client.read("K")
        #expect(bad.touches == (n < 2 ? 0 : 1))
        #expect(bad.requests.count == (n == 5 ? 2 : 1))
        #expect(bad.closes == 1 && bad.client.rows == nil)
    }
    for interrupt in [false, true] {
        let late = Script()
        await late.client.open()
        await late.client.read("K")
        if interrupt { late.interrupt = .history("K") }
        else { late.time += .seconds(43200) }
        await late.client.read("K")
        #expect(late.requests.count == (interrupt ? 4 : 3))
        #expect(late.client.rows == nil && late.closes == 1)
    }
}
