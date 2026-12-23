import Foundation
import Testing
@testable import DeskCore

private func slice(_ byte: UInt8) -> Data { Data(repeating: byte, count: 20) }

private func pin(_ user: uid_t, _ path: String, _ bytes: UInt8...) -> PeerPin {
    PeerPin(uid: user, executable: path, hashes: bytes.map(slice))
}

private func roles(_ worker: PeerPin = pin(500, "/worker", 1, 2),
                   installer: PeerPin = pin(502, "/installer", 3),
                   setup: PeerPin = pin(501, "/setup", 4)) -> EnrollmentPins? {
    EnrollmentPins(worker: worker, installer: installer, setup: setup,
                   desk: pin(501, "/desk", 5), broker: pin(500, "/broker", 6),
                   consumer: pin(500, "/child", 7))
}

@Test func enrollmentRoleSeparation() throws {
    let pins = try #require(roles())
    #expect(pins.worker.hashes == [slice(1), slice(2)])
    #expect(pins.installer.uid == 502)
    #expect(pins.setup.uid == 501)
    #expect(roles(pin(501, "/worker", 1)) == nil)
    #expect(roles(installer: pin(500, "/installer", 3)) == nil)
    #expect(roles(installer: pin(501, "/installer", 3)) == nil)
    #expect(roles(installer: pin(0, "/installer", 3)) == nil)
    #expect(roles(setup: pin(502, "/setup", 4)) == nil)
    #expect(roles(pin(500, "/worker", 1, 1)) == nil)
    #expect(roles(pin(500, "/worker\0x", 1)) == nil)
    #expect(roles(pin(500, "/worker")) == nil)
    for (path, byte) in [("/installer", 3), ("/setup", 4), ("/desk", 5),
                         ("/broker", 6), ("/child", 7)] {
        #expect(roles(pin(500, path, 1)) == nil)
        #expect(roles(pin(500, "/worker", 1, UInt8(byte))) == nil)
    }
}

@Test func enrollmentChannelBurns() throws {
    let pins = try #require(roles())
    let connection = NSObject()
    func fresh() -> EnrollmentChannel { EnrollmentChannel(connection, pin: pins.worker) }
    let early = fresh()
    #expect(early.check(remote: connection) { slice(1) } == nil)
    #expect(!early.arm { true })
    let failed = fresh()
    #expect(!failed.arm { false })
    #expect(!failed.arm { true })
    let twice = fresh()
    #expect(twice.arm { true })
    #expect(!twice.arm { true })
    #expect(twice.check(remote: connection) { slice(1) } == nil)
    let wrong = fresh()
    #expect(wrong.arm { true })
    #expect(wrong.check(remote: NSObject()) { slice(1) } == nil)
    #expect(wrong.check(remote: connection) { slice(1) } == nil)
    let unknown = fresh()
    #expect(unknown.arm { true })
    #expect(unknown.check(remote: connection) { slice(7) } == nil)
    for changed in [nil, slice(2)] {
        let peer = fresh()
        #expect(peer.arm { true })
        #expect(peer.check(remote: connection) { slice(1) } == slice(1))
        #expect(peer.check(remote: connection) { slice(1) } == slice(1))
        #expect(peer.check(remote: connection) { changed } == nil)
        #expect(peer.check(remote: connection) { slice(1) } == nil)
    }
    let ended = fresh()
    #expect(ended.arm { true })
    #expect(ended.check(remote: connection) {
        ended.invalidate()
        return slice(1)
    } == nil)
}

@Test func enrollmentRoleIDsAndInterruption() throws {
    let pins = try #require(roles())
    func valid(_ desk: uid_t, _ broker: uid_t, _ child: uid_t) -> Bool {
        EnrollmentPins(worker: pins.worker, installer: pins.installer, setup: pins.setup,
                       desk: pin(desk, "/desk", 5), broker: pin(broker, "/broker", 6),
                       consumer: pin(child, "/child", 7)) != nil
    }
    #expect(!valid(501, 510, 500))
    #expect(!valid(501, 500, 510))
    #expect(!valid(510, 500, 500))
    #expect(EnrollmentPins(worker: pins.worker, installer: pins.installer,
                           setup: pin(500, "/setup", 4), desk: pin(500, "/desk", 5),
                           broker: pin(500, "/broker", 6), consumer: pin(500, "/child", 7)) == nil)
    let peer = EnrollmentChannel(NSObject(), pin: pins.worker)
    #expect(!peer.arm {
        peer.invalidate()
        return true
    })
}
