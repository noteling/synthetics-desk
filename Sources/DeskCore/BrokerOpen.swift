import Foundation
import CryptoKit

struct BrokerScope: Equatable, Codable {
    struct Pair: Equatable, Codable {
        let home, employee: String
    }
    let installation, generation, owner: String
    let pairs: [Pair]
}

struct DeskBinding: Equatable, Codable {
    let scope: BrokerScope
    let publicKey, wrapped: Data
    let peer: Data // verified Desk cdhash
}

extension BrokerScope {
    func appendFields(to bytes: inout Data) {
        for id in [installation, generation, owner] +
            pairs.flatMap({ [$0.home, $0.employee] }) {
            withUnsafeBytes(of: UInt16(id.utf8.count).bigEndian) { bytes.append(contentsOf: $0) }
            bytes.append(contentsOf: id.utf8)
        }
    }

    var valid: Bool {
        let ids = [installation, generation, owner] + pairs.flatMap { [$0.home, $0.employee] }
        return !pairs.isEmpty &&
            Set(pairs.map(\.home)).count == pairs.count &&
            Set(pairs.map(\.employee)).count == pairs.count &&
            ids.allSatisfy {
                (1...256).contains($0.utf8.count) && $0.utf8.allSatisfy { (32...126).contains($0) }
            }
    }
}

/// Exactly one instance per accepted Desk connection, confined to the service
/// serial queue. Supply fresh verified policy/peer each time (nil on failure).
/// Invalidate on every transport error, interruption or global revocation.
final class BrokerOpen {
    typealias Instant = ContinuousClock.Instant
    private enum State {
        case fresh, pending(DeskBinding, Data, Instant), active(DeskBinding, Instant), closed
    }
    private var state = State.fresh
    private let now: () -> Instant
    init(now: @escaping () -> Instant = { .now }) { self.now = now }

    func begin(_ current: DeskBinding?) -> Data? {
        guard case .fresh = state, let b = current, b.scope.valid,
              b.peer.count == 20, !b.wrapped.isEmpty,
              (try? P256.Signing.PublicKey(x963Representation: b.publicKey)) != nil
        else { invalidate(); return nil }

        // Fixed domain and nonce (unique transaction for this connection),
        // fixed cdhash and key, then length-prefixed ASCII in policy order.
        var bytes = Data("SyntheticsDesk.Open.v1\0".utf8)
        bytes.append(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
        bytes.append(b.peer)
        bytes.append(b.publicKey)
        b.scope.appendFields(to: &bytes)
        state = .pending(b, bytes, now() + .seconds(60))
        return bytes
    }

    func finish(_ current: DeskBinding?, proof: Data) -> Bool {
        let previous = state
        invalidate()
        guard case let .pending(b, bytes, deadline) = previous,
              let current, current.scope.valid, current == b,
              let key = try? P256.Signing.PublicKey(x963Representation: b.publicKey),
              let signature = try? P256.Signing.ECDSASignature(derRepresentation: proof),
              key.isValidSignature(signature, for: bytes) else { return false }
        let verified = now()
        guard verified < deadline else { return false }
        state = .active(b, verified + .seconds(43200))
        return true
    }

    /// Logout is an authenticated terminal operation, not a read.
    func logout(_ current: DeskBinding?) -> Bool {
        defer { invalidate() }
        guard case let .active(b, deadline) = state,
              let current, current.scope.valid, b == current,
              now() < deadline else { return false }
        return true
    }

    // Check both before dispatch and before releasing the reply.
    func read(_ current: DeskBinding?, employee: String) -> BrokerScope.Pair? {
        guard case let .active(b, deadline) = state,
              let current, current.scope.valid, b == current,
              let pair = b.scope.pairs.first(where: { $0.employee.utf8.elementsEqual(employee.utf8) }),
              now() < deadline else { invalidate(); return nil }
        return pair
    }

    func invalidate() { state = .closed }
}

extension BrokerOpen {
    /// Synchronous, serial broker queue. The exchange must honor the supplied
    /// continuous deadline; never rely on its timeliness for authorization.
    func history(employee: String, current: () -> DeskBinding?,
                 exchange: (Data, Instant) -> Data?) -> [HistoryRow]? {
        guard let binding = current(),
              let pair = read(binding, employee: employee),
              let wire = HistoryWire(scope: binding.scope, pair: pair)
        else { invalidate(); return nil }

        let deadline = now() + .seconds(5)
        guard let response = exchange(wire.request, deadline),
              let rows = wire.rows(response),
              read(current(), employee: employee) == pair,
              now() < deadline
        else { invalidate(); return nil }
        return rows
    }
}

extension BrokerOpen {
    func authorized(_ current: DeskBinding?) -> Bool {
        switch state {
        case let .pending(b, _, deadline), let .active(b, deadline):
            guard let current, current.scope.valid, current == b else { return false }
            return now() < deadline
        case .fresh, .closed:
            return false
        }
    }
}
