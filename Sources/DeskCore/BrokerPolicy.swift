import Foundation
import HistoryTransport

/// Independent installer input. Never infer policy from a persisted binding.
private struct PinRecord: Codable {
    let executable: String
    let hashes: [Data]
    let uid: uid_t
    var pin: PeerPin { PeerPin(uid: uid, executable: executable, hashes: hashes) }
}

struct BrokerPolicy: Codable {
    private let version: Int
    private let consumer, desk: PinRecord
    private let scope: BrokerScope
    private let state: String
    private static let limit = 65536

    static func decode(_ bytes: Data, real: uid_t, effective: uid_t) -> BrokerService? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard bytes.count <= limit,
              let p = try? JSONDecoder().decode(Self.self, from: bytes),
              p.version == 1, (try? encoder.encode(p)) == bytes else { return nil }
        for path in [p.state, p.consumer.executable, p.desk.executable] {
            let parts = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
            guard path.hasPrefix("/"), path.utf8.allSatisfy({ (32...126).contains($0) }),
                  parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        }
        for pin in [p.consumer, p.desk] {
            guard Set(pin.hashes).count == pin.hashes.count else { return nil }
        }
        let service = BrokerService(scope: p.scope, desk: p.desk.pin, consumer: p.consumer.pin, state: p.state)
        return service.valid(real: real, effective: effective) ? service : nil
    }

    /// Fixed service path only; installer must stop the service before replacement.
    static func load(_ path: String) -> BrokerService? {
        guard let fd = InstallPath.acquire(path, .policy, service: geteuid()) else { return nil }
        defer { close(fd) }
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_size > 0, s.st_size <= limit else { return nil }
        var bytes = Data(count: Int(s.st_size))
        guard bytes.withUnsafeMutableBytes({ read(fd, $0.baseAddress, $0.count) }) == s.st_size
        else { return nil }
        return decode(bytes, real: getuid(), effective: geteuid())
    }
}

extension BrokerPolicy {
    fileprivate static func encode(_ service: BrokerService) -> Data? {
        func record(_ pin: PeerPin) -> PinRecord {
            PinRecord(executable: pin.executable, hashes: pin.hashes, uid: pin.uid)
        }
        let policy = Self(version: 1, consumer: record(service.consumer), desk: record(service.desk),
                          scope: service.scope, state: service.state)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try? encoder.encode(policy)
    }
}

/// Offline installer inputs only. Exact readback requires both artifacts;
/// path provenance, rollback protection and release verification are separate.
struct InstallPolicy {
    let broker, consumer: Data

    init?(_ approved: BrokerService) {
        let uid = approved.consumer.uid
        guard approved.state != approved.desk.executable,
              approved.state != approved.consumer.executable,
              let raw = BrokerPolicy.encode(approved),
              let parsed = BrokerPolicy.decode(raw, real: uid, effective: uid),
              let assignment = HistoryAssignment.encode(approved.scope),
              approved.scope.verifies(consumer: assignment, broker: parsed.scope)
        else { return nil }
        broker = raw
        consumer = assignment
    }

    func matches(broker: Data, consumer: Data) -> Bool {
        self.broker == broker && self.consumer == consumer
    }
}
