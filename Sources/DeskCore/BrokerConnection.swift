import Foundation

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
    private let session = BrokerOpen()
    private let epoch: BrokerEpoch
    private let policy: () -> BrokerScope?
    private let load: () -> DeskBinding?
    init(epoch: BrokerEpoch, policy: @escaping () -> BrokerScope?, load: @escaping () -> DeskBinding?) {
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
