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
        case publishing(SetupGrant)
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

    func invalidate() { lock.withLock { state = .closed } }

    func propose(_ connection: AnyObject, peer: () -> Data?) -> Data? {
        let verified = peer()
        return lock.withLock {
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
        return lock.withLock {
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
            guard case let .publishing(grant) = state, now() < deadline else { return nil }
            return grant
        }
    }

    /// Run off the invalidation queue. Transfer the one session under lock;
    /// neither signature verification nor staging nor installer I/O holds it.
    /// False after handoff is inconclusive: reconcile, never retry.
    func finish(_ connection: AnyObject, peer: () -> Data?, result: TouchEnrollment,
                store: any EnrollmentStore) -> Bool {
        let verified = peer()
        let session: BrokerEnroll? = lock.withLock {
            guard case let .bound(client, grant, session) = state,
                  connection === client, verified == setup else { state = .closed; return nil }
            state = .publishing(grant)
            return session
        }
        guard let session else { return false }
        defer { invalidate() }
        // current() checks the original deadline before proof validation.
        return session.finish(current(), result: result, store: store)
    }
}
