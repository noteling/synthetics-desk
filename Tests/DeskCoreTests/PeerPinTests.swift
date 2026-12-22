import Foundation
import Security
import Testing
@testable import DeskCore

private let path = "/Library/Desk/Broker"
private let hash = Data(repeating: 0xab, count: 20)
private func pin(_ hashes: [Data] = [hash], uid: uid_t = 310, at: String = path) -> PeerPin {
    PeerPin(uid: uid, executable: at, hashes: hashes)
}

@Test func peerPinRequirement() {
    var calls = [String]()
    let other = Data(repeating: 0xcd, count: 20)
    #expect(pin([hash, other]).arm { calls.append($0); return 0 })
    let expected = "(cdhash H\"" + String(repeating: "ab", count: 20) +
        "\" or cdhash H\"" + String(repeating: "cd", count: 20) + "\")"
    #expect(calls == [expected])
    var requirement: SecRequirement?
    #expect(SecRequirementCreateWithString(expected as CFString, [], &requirement) == errSecSuccess)
    #expect(!pin().arm { _ in 1 })
}

@Test func peerPinProvisioning() {
    #expect(pin().arm { _ in 0 })
    for bad in [pin([]), pin([hash, Data([2])]), pin(uid: 0), pin(uid: .max),
                pin(at: "Desk"), pin(at: "/Library/../Desk"), pin(at: "/Desk//Bin")] {
        #expect(!bad.arm { _ in Issue.record("armed invalid policy"); return 0 })
    }
}

@Test func peerPinLiveIdentity() {
    let p = pin()
    #expect(p.accepts(uid: 310, path: path, flags: 0x10002, entitlements: []))
    #expect(!p.accepts(uid: 311, path: path, flags: 0x10002, entitlements: []))
    #expect(!p.accepts(uid: 310, path: path + "-copy", flags: 0x10002, entitlements: []))
    #expect(!p.accepts(uid: 310, path: path, flags: 2, entitlements: []))
    #expect(!p.accepts(uid: 310, path: path, flags: 0x10002, entitlements: ["com.apple.security.get-task-allow"]))
}
