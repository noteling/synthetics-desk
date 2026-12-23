import Foundation
import CryptoKit

struct SetupGrant: Equatable {
    let scope: BrokerScope
    let setupPeer, deskPeer, transaction: Data
}

/// Atomically require live authorization, exact grant and absent binding,
/// consume the grant and publish one complete binding or fail closed.
protocol EnrollmentStore {
    func commitIfCurrent(_ grant: SetupGrant, binding: DeskBinding, unexpired: () -> Bool) -> Bool
}

final class BrokerEnroll {
    typealias Instant = ContinuousClock.Instant
    private enum State {
        case fresh, pending(SetupGrant, Data, Instant), closed
    }
    private var state = State.fresh
    private let now: () -> Instant
    init(now: @escaping () -> Instant = { .now }) { self.now = now }

    // One instance per verified setup connection on the service serial queue.
    // A grant comes only from protected authorization bound to this connection,
    // never an XPC argument or an unclaimed "next client" registration.
    func begin(_ grant: SetupGrant?) -> Data? {
        guard case .fresh = state, let g = grant, g.scope.valid,
              g.setupPeer.count == 20, g.deskPeer.count == 20,
              g.transaction.count == 32 else { invalidate(); return nil }
        var bytes = Data("SyntheticsDesk.Enroll.v1\0".utf8)
        bytes.append(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
        bytes.append(g.setupPeer)
        bytes.append(g.deskPeer)
        bytes.append(g.transaction)
        g.scope.appendFields(to: &bytes)
        state = .pending(g, bytes, now() + .seconds(60))
        return bytes
    }

    private func verify(_ current: SetupGrant?, _ result: TouchEnrollment) -> (SetupGrant, DeskBinding, Instant)? {
        let prior = state
        invalidate()
        guard case let .pending(g, bytes, deadline) = prior,
              let current, current.scope.valid, current == g,
              !result.wrapped.isEmpty,
              let key = try? P256.Signing.PublicKey(x963Representation: result.publicKey),
              let sig = try? P256.Signing.ECDSASignature(derRepresentation: result.proof),
              key.isValidSignature(sig, for: bytes), now() < deadline else { return nil }
        let binding = DeskBinding(scope: g.scope, publicKey: result.publicKey,
                                  wrapped: result.wrapped, peer: g.deskPeer)
        return (g, binding, deadline)
    }

    func finish(_ current: SetupGrant?, result: TouchEnrollment, store: any EnrollmentStore) -> Bool {
        guard let (g, binding, deadline) = verify(current, result) else { return false }
        return store.commitIfCurrent(g, binding: binding) { now() < deadline }
    }

    // Local capability, never serialized. Confine to the worker queue.
    final class Pending {
        let grant: SetupGrant
        let publicKey: Data
        private let file: BindingStore.Staged
        private let unexpired: () -> Bool

        fileprivate init(_ grant: SetupGrant, _ key: Data, _ file: BindingStore.Staged,
                         unexpired: @escaping () -> Bool) {
            self.grant = grant
            publicKey = key
            self.file = file
            self.unexpired = unexpired
        }

        func discard() { file.discard() }

        // Only after matching the installer's separate publication reply.
        func resume(gate: (() -> Bool) -> Bool) -> Bool {
            file.resume(unexpired: unexpired, gate: gate)
        }
    }

    func stage(_ current: SetupGrant?, result: TouchEnrollment, store: BindingStore) -> Pending? {
        guard let (g, binding, deadline) = verify(current, result),
              let file = store.stage(g, binding: binding, unexpired: { now() < deadline }) else { return nil }
        return Pending(g, binding.publicKey, file) { [now] in now() < deadline }
    }

    func invalidate() { state = .closed }
}
