import Foundation
import XPC

/// Independent release inputs. This checks role separation, not provenance,
/// filesystem aliases, signatures or permission to start a transaction.
struct EnrollmentPins {
    let worker, installer, setup: PeerPin

    init?(worker: PeerPin, installer: PeerPin, setup: PeerPin,
          desk: PeerPin, broker: PeerPin, consumer: PeerPin) {
        guard worker.uid == broker.uid, worker.uid == consumer.uid,
              setup.uid == desk.uid, worker.uid != setup.uid,
              installer.uid != worker.uid, installer.uid != setup.uid else { return nil }
        var paths = Set<String>()
        var hashes = Set<Data>()
        for pin in [worker, installer, setup, desk, broker, consumer] {
            guard pin.configured, pin.executable.utf8.allSatisfy({ (32...126).contains($0) }),
                  paths.insert(pin.executable).inserted else { return nil }
            for hash in pin.hashes {
                guard hashes.insert(hash).inserted else { return nil }
            }
        }
        self.worker = worker
        self.installer = installer
        self.setup = setup
    }
}

/// Single serial queue. A nested attempt or invalidation during a callback
/// must not let the outer call restore authority.
final class EnrollmentChannel {
    private enum State { case fresh, checking, active(Data?), ended }
    private var state = State.fresh
    private let connection: AnyObject
    private let pin: PeerPin

    init(_ connection: AnyObject, pin: PeerPin) {
        self.connection = connection
        self.pin = pin
    }

    func invalidate() { state = .ended }

    func arm(_ install: () -> Bool) -> Bool {
        guard case .fresh = state else { invalidate(); return false }
        state = .checking
        guard install(), case .checking = state else { invalidate(); return false }
        state = .active(nil)
        return true
    }

    func check(remote: AnyObject?, verify: () -> Data?) -> Data? {
        guard case let .active(first) = state, remote === connection else {
            invalidate()
            return nil
        }
        state = .checking
        guard let hash = verify(), case .checking = state,
              pin.hashes.contains(hash), first == nil || first == hash else {
            invalidate()
            return nil
        }
        state = .active(hash)
        return hash
    }
}

/// Create once on the preselected connection before activation. The transport
/// owns cancellation, invalidation, lifecycle, schema and deadline handling.
final class EnrollmentPeer {
    private let channel: EnrollmentChannel
    private let pin: PeerPin

    init?(_ connection: xpc_connection_t, pin: PeerPin) {
        channel = EnrollmentChannel(connection, pin: pin)
        self.pin = pin
        guard channel.arm({ pin.arm(connection) }) else { return nil }
    }

    func verifiedHash(_ original: xpc_object_t) -> Data? {
        guard xpc_get_type(original) == XPC_TYPE_DICTIONARY else {
            invalidate()
            return nil
        }
        return channel.check(remote: xpc_dictionary_get_remote_connection(original)) {
            pin.verifiedHash(original)
        }
    }

    func invalidate() { channel.invalidate() }
}
