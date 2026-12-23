import CryptoKit
import Foundation

/// Installer serial queue, one instance per pinned setup connection and
/// trusted local prompt. Neither this reference nor its callback crosses IPC.
final class InstallDecision {
    typealias Instant = ContinuousClock.Instant
    private let connection: AnyObject
    let service: BrokerService
    let setupPeer, deskPeer, transaction: Data
    let deadline: Instant
    private let now: () -> Instant
    private enum State { case pending, retiring, bootstrapping, confirmed, closed }
    private var state = State.pending

    init?(connection: AnyObject, service: BrokerService, setupPeer: Data, deskPeer: Data,
          deadline: Instant, now: @escaping () -> Instant = { .now }) {
        guard InstallPolicy(service) != nil,
              setupPeer.count == 20,
              !service.desk.hashes.contains(setupPeer),
              !service.consumer.hashes.contains(setupPeer),
              service.desk.hashes.contains(deskPeer) else { return nil }
        self.connection = connection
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
        /// creation and sync. Transfer the bootstrap once, in this turn.
        func finish(_ record: RetirementRecord?) -> Bootstrap? {
            guard owner.state == .retiring, record?.transaction == transaction,
                  owner.now() < owner.deadline else { owner.cancel(); return nil }
            owner.state = .bootstrapping
            return Bootstrap(owner)
        }
    }

    /// Installer-local. Never pass the reference to the worker. Send only
    /// the immutable fields on its dedicated trusted bootstrap channel.
    final class Bootstrap {
        private let owner: InstallDecision
        fileprivate init(_ owner: InstallDecision) { self.owner = owner }
        var deadline: Instant { owner.deadline }
        var transaction: Data { owner.transaction }
        var scope: BrokerScope { owner.service.scope }
        var setupPeer: Data { owner.setupPeer }
        var deskPeer: Data { owner.deskPeer }

        /// Forward only to this transaction's pinned worker, which alone
        /// can check the nonce. verified is from the original dictionary.
        func echo(_ connection: AnyObject, verified: Data?, nonce: Data) -> Data? {
            guard owner.state == .bootstrapping, connection === owner.connection,
                  verified == setupPeer, nonce.count == 32,
                  owner.now() < deadline else { owner.cancel(); return nil }
            owner.state = .confirmed
            return nonce
        }

        /// Local echo accepted and still live. NOT publication approval.
        var confirmed: Bool { owner.state == .confirmed && owner.now() < deadline }
    }
}

/// Installer IO queue. Borrow an independently pinned private installer
/// directory descriptor, never the service directory. The installer must
/// already be running under its trusted UID. No receipt recovery from disk.
struct RetirementRecord: Sendable {
    fileprivate let transaction: Data
    private init(_ transaction: Data) { self.transaction = transaction }

    static func persist(_ transaction: Data, in directory: Int32,
                        sync: (Int32) -> Bool = { fsync($0) == 0 }) -> Self? {
        var s = stat()
        guard transaction.count == 32, fstat(directory, &s) == 0,
              InstallPath.allowed(s.st_mode, s.st_uid, s.st_nlink, .state, root: 0, service: geteuid()),
              InstallPath.noExtendedACL(directory) else { return nil }
        let name = "retired-" + SHA256.hash(data: transaction).map { String(format: "%02x", $0) }.joined()
        let fd = openat(directory, name, O_WRONLY | O_CLOEXEC | O_NOFOLLOW | O_EXCL | O_CREAT, 0o600)
        guard fd >= 0 else { return nil }
        // Never unlink on failure: even an uncertain retirement is spent.
        let complete = sync(fd) && sync(directory)
        guard close(fd) == 0, complete else { return nil }
        return Self(transaction)
    }
}
