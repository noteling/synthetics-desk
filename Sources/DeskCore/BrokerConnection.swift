import Foundation
import XPC

/// Shared by all connections accepted since the last logout. Confinement:
/// service serial queue. Rotate to a new epoch only for newly accepted peers.
final class BrokerEpoch {
    private(set) var revoked = false
    func revoke() { revoked = true }
}

/// One per Desk transport, never keyed by caller data. Supply the live
/// message pin check on each call, not a previously verified hash.
final class BrokerConnection {
    struct Challenge: Equatable {
        let publicKey, wrapped, bytes: Data
    }
    private let session: BrokerOpen
    private let now: () -> ContinuousClock.Instant
    private let epoch: BrokerEpoch
    private let policy: () -> BrokerScope?
    private let load: () -> DeskBinding?
    init(epoch: BrokerEpoch, policy: @escaping () -> BrokerScope?, load: @escaping () -> DeskBinding?,
         now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.now = now
        session = BrokerOpen(now: now)
        self.epoch = epoch
        self.policy = policy
        self.load = load
    }

    private func current(_ peer: () -> Data?) -> DeskBinding? {
        guard let hash = peer(), let scope = policy(), scope.valid,
              let binding = load(), binding.scope.valid, binding.scope == scope,
              binding.peer == hash, !epoch.revoked else { return nil }
        return binding
    }

    func invalidate() { session.invalidate() }
    func begin(peer: () -> Data?) -> Challenge? {
        guard let b = current(peer), let bytes = session.begin(b) else { invalidate(); return nil }
        return Challenge(publicKey: b.publicKey, wrapped: b.wrapped, bytes: bytes)
    }
    func finish(proof: Data, peer: () -> Data?) -> Bool {
        session.finish(current(peer), proof: proof)
    }
    func history(employee: String, peer: () -> Data?,
                 exchange: (Data, ContinuousClock.Instant) -> Data?) -> [HistoryRow]? {
        session.history(employee: employee, current: { current(peer) }, exchange: exchange)
    }
}

enum DeskResponse: Equatable {
    case challenge(BrokerConnection.Challenge), opened, rows([HistoryRow]), loggedOut
}

extension BrokerConnection {
    /// A nil result requires transport cancellation. On loggedOut the
    /// listener must also retire every connection sharing this epoch.
    func route(_ message: xpc_object_t, peer: () -> Data?,
               exchange: (Data, ContinuousClock.Instant) -> Data?) -> DeskResponse? {
        guard let request = DeskRequest(message) else { invalidate(); return nil }
        switch request {
        case .begin:
            return begin(peer: peer).map(DeskResponse.challenge)
        case let .finish(proof):
            return finish(proof: proof, peer: peer) ? .opened : nil
        case let .history(employee):
            return history(employee: employee, peer: peer, exchange: exchange).map(DeskResponse.rows)
        case .logoutAll:
            guard session.logout(current(peer)) else { return nil }
            epoch.revoke()
            return .loggedOut
        }
    }
}

extension BrokerConnection {
    /// Caller must discard even a populated reply on false, and submit
    /// immediately on true, without leaving the serial queue.
    func prepare(_ message: xpc_object_t, reply: xpc_object_t, peer: () -> Data?,
                 exchange: (Data, ContinuousClock.Instant) -> Data?) -> Bool {
        let readLimit = now() + .seconds(5)
        guard let response = route(message, peer: peer, exchange: exchange) else { return false }
        response.write(to: reply)
        // No data on logout; revocation is already committed.
        if response == .loggedOut { return true }
        guard session.authorized(current(peer)) else { invalidate(); return false }
        if case .rows = response, now() >= readLimit { invalidate(); return false }
        return true
    }
}
