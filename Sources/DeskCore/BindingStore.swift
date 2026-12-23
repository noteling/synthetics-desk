import Foundation
import CryptoKit

/// Borrow a pinned directory descriptor from service bootstrap. Requires
/// protected ancestors, no ACL grants, one dedicated UID and one serial writer.
/// Never service enrollment from a missing binding alone. The connection's
/// one-shot setup state must already have been consumed by BrokerEnroll.
final class BindingStore: EnrollmentStore {
    private let directory: Int32
    private let current: () -> SetupGrant?
    private let limit = 1_048_576

    // Offline serial decision only. Never block the invalidation queue on IPC.
    // Real transport must split staging and one-shot resume, retaining spent
    // state and original deadlines across suspension.
    private let authorizePublication: (SetupGrant, Data) -> Bool

    init(directory: Int32, authorizePublication: @escaping (SetupGrant, Data) -> Bool,
         current: @escaping () -> SetupGrant?) {
        self.directory = directory
        self.authorizePublication = authorizePublication
        self.current = current
    }

    private var trusted: Bool {
        var s = stat()
        return fstat(directory, &s) == 0 && s.st_uid == geteuid() &&
            s.st_mode == S_IFDIR | 0o700 && InstallPath.noExtendedACL(directory)
    }

    private func encode(_ b: DeskBinding) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard b.scope.valid, b.peer.count == 20, !b.wrapped.isEmpty,
              b.wrapped.count <= limit,
              (try? P256.Signing.PublicKey(x963Representation: b.publicKey)) != nil,
              let bytes = try? encoder.encode(b), bytes.count <= limit else { return nil }
        return bytes
    }

    // Caller must still match against independent current policy and live peer.
    func load() -> DeskBinding? {
        guard trusted else { return nil }
        let fd = openat(directory, "binding", O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_uid == geteuid(), s.st_nlink == 1,
              s.st_mode == S_IFREG | 0o600, s.st_size > 0, s.st_size <= limit,
              InstallPath.noExtendedACL(fd) else { return nil }
        var bytes = Data(count: Int(s.st_size))
        guard bytes.withUnsafeMutableBytes({ read(fd, $0.baseAddress, $0.count) }) == s.st_size,
              let b = try? JSONDecoder().decode(DeskBinding.self, from: bytes),
              encode(b) == bytes else { return nil }
        return b
    }

    // Defense in depth: the installer must also retire the authorization
    // before handing off a live, non-reconstructible connection grant.
    // Never remove a spent marker, even if staging or publication fails.
    private func spend(_ transaction: Data) -> Bool {
        guard transaction.count == 32 else { return false }
        let name = "spent-" + SHA256.hash(data: transaction).map { String(format: "%02x", $0) }.joined()
        let fd = openat(directory, name, O_WRONLY | O_CLOEXEC | O_NOFOLLOW | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { return false }
        let synced = fsync(fd) == 0 && fsync(directory) == 0
        return close(fd) == 0 && synced
    }

    // Swift equality alone can equate an invalid identifier to a valid one.
    private func matchesCurrent(_ grant: SetupGrant) -> Bool {
        guard let live = current(), live.scope.valid else { return false }
        return live == grant
    }

    func commitIfCurrent(_ grant: SetupGrant, binding b: DeskBinding, unexpired: () -> Bool) -> Bool {
        guard trusted, grant.scope.valid, grant.setupPeer.count == 20, grant.scope == b.scope, grant.deskPeer == b.peer,
              let bytes = encode(b), matchesCurrent(grant), unexpired(),
              spend(grant.transaction) else { return false }
        let name = "pending-" + UUID().uuidString
        let fd = openat(directory, name, O_WRONLY | O_CLOEXEC | O_NOFOLLOW | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { return false }
        defer { unlinkat(directory, name, 0) }
        let staged = fchmod(fd, 0o600) == 0 && InstallPath.noExtendedACL(fd) &&
            bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) } == bytes.count &&
            fsync(fd) == 0
        guard close(fd) == 0, staged, authorizePublication(grant, b.publicKey),
              matchesCurrent(grant), unexpired() else { return false }
        return renameatx_np(directory, name, directory, "binding", UInt32(RENAME_EXCL)) == 0
    }
}
