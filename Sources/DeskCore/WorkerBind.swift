import CryptoKit
import Foundation

/// One worker per retired installer decision. Inputs (including the original
/// deadline) are trusted bootstrap state, never supplied by the setup peer.
/// Retain the actual transport objects. Supply PeerPin.verifiedHash on each
/// original incoming dictionary, not a cached hash. Either channel closing,
/// cancellation or malformed traffic must call invalidate().
final class WorkerBind {
    typealias Instant = ContinuousClock.Instant
    private enum State {
        case fresh
        case provisional(AnyObject, Data)
        case bound(AnyObject, SetupGrant, BrokerEnroll)
        case staging(AnyObject, SetupGrant)
        case waiting(AnyObject, SetupGrant)
        case resuming(AnyObject, SetupGrant)
        case closed
    }
    private let lock = NSLock()
    private var state = State.fresh
    private let installer: AnyObject
    private let hash, setup, desk, transaction: Data
    private let scope: BrokerScope
    private let deadline: Instant
    private let now: () -> Instant

    init(installer: AnyObject, hash: Data, scope: BrokerScope, setup: Data, desk: Data,
         transaction: Data, deadline: Instant, now: @escaping () -> Instant = { .now }) {
        self.installer = installer
        self.hash = hash
        self.scope = scope
        self.setup = setup
        self.desk = desk
        self.transaction = transaction
        self.deadline = deadline
        self.now = now
    }

    private var pending: BrokerEnroll.Pending?

    deinit { pending?.discard() }

    // A closed state consumes any suspended file exactly once. Never do
    // cleanup IO under the lock. During stage/resume the IO caller owns it.
    private func transition<T>(_ body: () -> T) -> T {
        lock.lock()
        let result = body()
        var abandoned: BrokerEnroll.Pending?
        if case .closed = state {
            abandoned = pending
            pending = nil
        }
        lock.unlock()
        abandoned?.discard()
        return result
    }

    func invalidate() { transition { state = .closed } }

    func propose(_ connection: AnyObject, peer: () -> Data?) -> Data? {
        let verified = peer()
        return transition {
            guard case .fresh = state, connection !== installer,
                  verified == setup, setup.count == 20, hash.count == 20,
                  desk.count == 20, transaction.count == 32, scope.valid,
                  now() < deadline else { state = .closed; return nil }
            let nonce = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            state = .provisional(connection, nonce)
            return nonce
        }
    }

    /// Only the private installer hop may confirm the setup echo.
    /// Send the returned challenge only to the provisional connection.
    func confirm(_ connection: AnyObject, echo: Data, peer: () -> Data?) -> Data? {
        let verified = peer()
        return transition {
            guard case let .provisional(client, nonce) = state,
                  connection === installer, verified == hash, echo == nonce,
                  now() < deadline else { state = .closed; return nil }
            let grant = SetupGrant(scope: scope, setupPeer: setup, deskPeer: desk, transaction: transaction)
            let session = BrokerEnroll(now: now)
            guard let bytes = session.begin(grant), now() < deadline else { state = .closed; return nil }
            state = .bound(client, grant, session)
            return bytes
        }
    }

    /// Local liveness for BindingStore.current, NOT final installer approval.
    func current() -> SetupGrant? {
        lock.withLock {
            switch state {
            case let .staging(_, grant), let .waiting(_, grant), let .resuming(_, grant):
                return now() < deadline ? grant : nil
            default: return nil
            }
        }
    }

    struct Request {
        let grant: SetupGrant
        let publicKey: Data
    }

    /// Stage off queue. Send only the request on the original installer
    /// channel. Keep the directory descriptor alive through cleanup.
    func stage(_ connection: AnyObject, peer: () -> Data?, result: TouchEnrollment,
               store: BindingStore) -> Request? {
        let verified = peer()
        let session: BrokerEnroll? = transition {
            guard case let .bound(client, grant, session) = state,
                  connection === client, verified == setup else { state = .closed; return nil }
            state = .staging(client, grant)
            return session
        }
        guard let session,
              let file = session.stage(current(), result: result, store: store)
        else { invalidate(); return nil }
        return transition {
            pending = file
            guard case let .staging(client, grant) = state,
                  now() < deadline else { state = .closed; return nil }
            state = .waiting(client, grant)
            return Request(grant: grant, publicKey: file.publicKey)
        }
    }

    /// Only an affirmative final installer decision. All other outcomes
    /// invalidate. False after handoff is inconclusive; reconcile, never retry.
    func approve(_ connection: AnyObject, peer: () -> Data?, grant: SetupGrant,
                 publicKey: Data) -> Bool {
        let verified = peer()
        let file: BrokerEnroll.Pending? = transition {
            guard case let .waiting(client, expected) = state, let file = pending,
                  connection === installer, verified == hash,
                  grant.scope.valid, grant == expected, publicKey == file.publicKey,
                  now() < deadline else { state = .closed; return nil }
            pending = nil
            state = .resuming(client, expected)
            return file
        }
        guard let file else { return false }
        defer { invalidate() }
        return file.resume { rename in
            lock.withLock {
                guard case .resuming = state, now() < deadline else { return false }
                return rename()
            }
        }
    }
}
