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
    private enum State { case pending, retiring, bootstrapping, bound, confirmed, recording, closed }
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

        // Copy on the installer queue. Only the immutable request goes to IO.
        var request: GenerationRetirement {
            GenerationRetirement(generation: owner.service.scope.generation, transaction: transaction)
        }

        /// Resume on the original queue after exclusive protected record
        /// creation and sync. Transfer the bootstrap once, in this turn.
        func finish(_ record: RetirementRecord?) -> Bootstrap? {
            guard owner.state == .retiring, let record, record.transaction == transaction,
                  owner.now() < owner.deadline else { owner.cancel(); return nil }
            owner.state = .bootstrapping
            return Bootstrap(owner, record.directory)
        }
    }

    /// Installer-local. Never pass the reference to the worker. Send only
    /// the immutable fields on its dedicated trusted bootstrap channel.
    final class Bootstrap {
        private let owner: InstallDecision
        private let directory: DecisionDirectory
        fileprivate init(_ owner: InstallDecision, _ directory: DecisionDirectory) {
            self.owner = owner
            self.directory = directory
        }
        private var worker: AnyObject?
        private var slice: Data?

        struct Fields {
            let deadline: Instant
            let transaction: Data
            let scope: BrokerScope
            let setupPeer, deskPeer: Data
        }

        /// Only on the independently provisioned private channel, after
        /// adapter verification of the worker hello (not first inbound).
        func bindWorker(_ connection: AnyObject, verified: Data?) -> Fields? {
            guard owner.state == .bootstrapping, connection !== owner.connection,
                  let verified, verified.count == 20, verified != owner.setupPeer,
                  !owner.service.desk.hashes.contains(verified),
                  !owner.service.consumer.hashes.contains(verified),
                  owner.now() < owner.deadline else { owner.cancel(); return nil }
            worker = connection
            slice = verified
            owner.state = .bound
            return Fields(deadline: owner.deadline, transaction: owner.transaction,
                          scope: owner.service.scope, setupPeer: owner.setupPeer, deskPeer: owner.deskPeer)
        }

        /// Forward only to this transaction's pinned worker, which alone
        /// can check the nonce. verified is from the original dictionary.
        func echo(_ connection: AnyObject, verified: Data?, nonce: Data) -> Data? {
            guard owner.state == .bound, connection === owner.connection,
                  verified == owner.setupPeer, nonce.count == 32,
                  owner.now() < owner.deadline else { owner.cancel(); return nil }
            owner.state = .confirmed
            return nonce
        }

        /// Local echo accepted and still live. NOT publication approval.
        var confirmed: Bool { owner.state == .confirmed && owner.now() < owner.deadline }

        /// Reverify the request dictionary. Worker independently checked
        /// the proof and staged this key; the installer never sees a wrapper.
        func prepare(_ connection: AnyObject, verified: Data?, grant: SetupGrant,
                     publicKey: Data) -> Publication? {
            let expected = SetupGrant(scope: owner.service.scope, setupPeer: owner.setupPeer,
                                      deskPeer: owner.deskPeer, transaction: owner.transaction)
            guard owner.state == .confirmed, connection === worker, let slice, verified == slice,
                  grant.scope.valid, grant == expected, publicKey.count == 65,
                  let key = try? P256.Signing.PublicKey(x963Representation: publicKey),
                  key.x963Representation == publicKey,
                  owner.now() < owner.deadline else { owner.cancel(); return nil }
            owner.state = .recording
            return Publication(owner, connection, PublicationIntent(expected, slice, publicKey, directory))
        }
    }

    final class Publication {
        private let owner: InstallDecision
        private let worker: AnyObject
        let intent: PublicationIntent

        fileprivate init(_ owner: InstallDecision, _ worker: AnyObject, _ intent: PublicationIntent) {
            self.owner = owner
            self.worker = worker
            self.intent = intent
        }

        struct Approval {
            let channel: AnyObject
            let grant: SetupGrant
            let publicKey: Data
        }

        /// Original serial queue. Submit immediately on channel in this
        /// turn. No retries; even a lost response may mean publication.
        func finish(_ receipt: PublicationIntent.Receipt?) -> Approval? {
            defer { owner.cancel() }
            guard owner.state == .recording, receipt?.intent == intent,
                  owner.now() < owner.deadline else { return nil }
            return Approval(channel: worker, grant: intent.grant, publicKey: intent.publicKey)
        }
    }
}

/// Burn the generation BEFORE bootstrap, not after a timeout when the
/// installer may already be dead. A fresh transaction cannot reuse it.
/// Requires the same protected, nonrollback directory across restarts.
struct GenerationRetirement: Sendable {
    fileprivate let generation: String
    fileprivate let transaction: Data

    func persist(in directory: Int32) -> RetirementRecord? {
        guard let pin = DecisionDirectory(directory),
              record("generation-", Data(generation.utf8), Data(), directory, { fsync($0) == 0 }),
              let receipt = RetirementRecord.persist(transaction, in: directory),
              receipt.directory == pin else { return nil }
        return receipt
    }
}

/// Transaction-only primitive; not sufficient for generation fencing.
/// Installer IO queue. Borrow an independently pinned private installer
/// directory descriptor, never the service directory. The installer must
/// already be running under its trusted UID. No receipt recovery from disk.
struct RetirementRecord: Sendable {
    fileprivate let transaction: Data
    fileprivate let directory: DecisionDirectory

    static func persist(_ transaction: Data, in directory: Int32,
                        sync: (Int32) -> Bool = { fsync($0) == 0 }) -> Self? {
        guard transaction.count == 32,
              let pin = DecisionDirectory(directory),
              record("retired-", transaction, Data(), directory, sync) else { return nil }
        return Self(transaction: transaction, directory: pin)
    }
}

/// Possible publication only. Never replay from disk or infer success.
/// Pass just this immutable value to the installer IO queue.
struct PublicationIntent: Encodable, Equatable, Sendable {
    private let version = 1
    private let scope: BrokerScope
    private let transaction, setupPeer, deskPeer, workerPeer: Data
    fileprivate let publicKey: Data

    private let directory: DecisionDirectory
    private enum CodingKeys: CodingKey {
        case version, scope, transaction, setupPeer, deskPeer, workerPeer, publicKey
    }

    fileprivate init(_ grant: SetupGrant, _ worker: Data, _ key: Data, _ directory: DecisionDirectory) {
        self.directory = directory
        scope = grant.scope
        transaction = grant.transaction
        setupPeer = grant.setupPeer
        deskPeer = grant.deskPeer
        workerPeer = worker
        publicKey = key
    }

    fileprivate var grant: SetupGrant {
        SetupGrant(scope: scope, setupPeer: setupPeer, deskPeer: deskPeer, transaction: transaction)
    }

    struct Receipt: Sendable {
        fileprivate let intent: PublicationIntent
    }

    var name: String { recordName("intent-", transaction) }

    func persist(in directory: Int32, sync: (Int32) -> Bool = { fsync($0) == 0 }) -> Receipt? {
        guard DecisionDirectory(directory) == self.directory,
              let data = try? JSONEncoder().encode(self),
              record("intent-", transaction, data, directory, sync) else { return nil }
        return Receipt(intent: self)
    }
}

private func recordName(_ prefix: String, _ transaction: Data) -> String {
    prefix + SHA256.hash(data: transaction).map { String(format: "%02x", $0) }.joined()
}

// The adapter retains the original pin throughout; each borrow must
// remain stable through close. A descriptor number alone can be reused.
fileprivate struct DecisionDirectory: Equatable, Sendable {
    private let device: dev_t
    private let inode: ino_t

    init?(_ directory: Int32) {
        var s = stat()
        guard fstat(directory, &s) == 0,
              InstallPath.allowed(s.st_mode, s.st_uid, s.st_nlink, .state, root: 0, service: geteuid()),
              InstallPath.noExtendedACL(directory) else { return nil }
        device = s.st_dev
        inode = s.st_ino
    }
}

private func record(_ prefix: String, _ transaction: Data, _ data: Data, _ directory: Int32,
                    _ sync: (Int32) -> Bool) -> Bool {
    let fd = openat(directory, recordName(prefix, transaction),
                    O_WRONLY | O_CLOEXEC | O_NOFOLLOW | O_EXCL | O_CREAT, 0o600)
    guard fd >= 0 else { return false }
    // Never unlink on failure: even partial or uncertain records are spent.
    let written = data.isEmpty || data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) == $0.count }
    let complete = written && sync(fd) && sync(directory)
    return close(fd) == 0 && complete
}
