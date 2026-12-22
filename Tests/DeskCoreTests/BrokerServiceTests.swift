import Foundation
import Testing
@testable import DeskCore

@Test func serviceRoles() {
    for fault in ["none", "scope", "same", "root", "effective", "real", "path", "hash", "desk", "consumer"] {
        let scope = BrokerScope(installation: "i", generation: "g", owner: fault == "scope" ? "" : "o",
                                pairs: [.init(home: "h", employee: "e")])
        let service: uid_t = fault == "root" ? 0 : 500
        let desk = PeerPin(uid: fault == "same" ? service : 501, executable: "/desk",
                           hashes: [Data(repeating: 2, count: fault == "desk" ? 19 : 20)])
        let child = PeerPin(uid: service, executable: fault == "path" ? "/desk" : "/consumer",
                            hashes: fault == "consumer" ? [] :
                                [Data(repeating: fault == "hash" ? 2 : 3, count: 20)])
        let config = BrokerService(scope: scope, desk: desk, consumer: child, state: "/state")
        let valid = config.valid(real: fault == "real" ? 502 : service,
                                 effective: fault == "effective" ? 502 : service)
        #expect(valid == (fault == "none"), "\(fault)")
    }
}
