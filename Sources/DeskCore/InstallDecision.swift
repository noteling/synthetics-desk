import CryptoKit
import Foundation

/// Installer serial queue, one instance per pinned setup connection and
/// trusted local prompt. Neither this reference nor its callback crosses IPC.
final class InstallDecision {
    typealias Instant = ContinuousClock.Instant
    let service: BrokerService
    let setupPeer, deskPeer, transaction: Data
    let deadline: Instant
    private let now: () -> Instant
    private enum State { case pending, retiring, closed }
    private var state = State.pending

    init?(service: BrokerService, setupPeer: Data, deskPeer: Data,
          deadline: Instant, now: @escaping () -> Instant = { .now }) {
        guard InstallPolicy(service) != nil,
              setupPeer.count == 20,
              !service.desk.hashes.contains(setupPeer),
              !service.consumer.hashes.contains(setupPeer),
              service.desk.hashes.contains(deskPeer) else { return nil }
        self.service = service
        self.setupPeer = setupPeer
        self.deskPeer = deskPeer
        self.deadline = deadline
        self.now = now
        transaction = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    func cancel() { state = .closed }

    /// Only the prompt's own callback. Duplicate responses burn pending work.
    func respond(approved: Bool) -> Retirement? {
        guard state == .pending, approved, now() < deadline else { cancel(); return nil }
        state = .retiring
        return Retirement(self)
    }

    final class Retirement {
        private let owner: InstallDecision
        fileprivate init(_ owner: InstallDecision) { self.owner = owner }
        var transaction: Data { owner.transaction }

        /// Resume on the original queue after exclusive protected record
        /// creation and sync. Only true permits proceeding to worker bootstrap
        /// in this queue turn. Not a SetupGrant or publication approval.
        func finish(synced: Bool) -> Bool {
            defer { owner.cancel() }
            return owner.state == .retiring && synced && owner.now() < owner.deadline
        }
    }
}
