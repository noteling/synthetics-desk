import Foundation
import Observation

/// One launch attempt. No connection replacement, background reauthentication
/// or persistence. Consumers render these properties, not a cached response.
@Observable @MainActor
final class ReadClient {
    typealias Instant = ContinuousClock.Instant
    private enum Phase { case fresh, busy, active, ended }
    private var phase = Phase.fresh
    private let scope: BrokerScope
    private let desk: Data
    private let call: @MainActor (DeskRequest) async -> DeskResponse?
    private let sign: @MainActor (BrokerConnection.Challenge) async -> Data?
    private let close: () -> Void
    private let now: () -> Instant
    private var deadline: Instant?
    private var timer: Task<Void, Never>?
    private(set) var rows: [HistoryRow]?
    private(set) var employee: String?

    init(scope: BrokerScope, desk: Data, call: @escaping @MainActor (DeskRequest) async -> DeskResponse?,
         sign: @escaping @MainActor (BrokerConnection.Challenge) async -> Data?,
         close: @escaping () -> Void, now: @escaping () -> Instant = { .now }) {
        self.scope = scope
        self.desk = desk
        self.call = call
        self.sign = sign
        self.close = close
        self.now = now
    }

    func stop() {
        guard phase != .ended else { return }
        phase = .ended
        rows = nil
        employee = nil
        timer?.cancel()
        close()
    }

    private func limit(_ duration: Duration) {
        timer?.cancel()
        let end = now() + duration
        deadline = end
        timer = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: end) } catch { return }
            guard !Task.isCancelled else { return }
            self?.stop()
        }
    }

    private var current: Bool {
        guard let deadline else { return false }
        return phase == .busy && !Task.isCancelled && now() < deadline
    }

    func open() async {
        guard phase == .fresh, !Task.isCancelled else { stop(); return }
        phase = .busy
        limit(.seconds(60))
        guard case let .challenge(c) = await call(.begin), current,
              c.matches(scope: scope, desk: desk),
              let proof = await sign(c), current
        else { stop(); return }
        // Start our cap before the broker can accept the proof.
        limit(.seconds(43200))
        guard case .opened = await call(.finish(proof)), current else { stop(); return }
        phase = .active
    }

    private func take() -> Bool {
        guard phase == .active else { return false }
        phase = .busy
        rows = nil
        employee = nil
        return current
    }

    func read(_ id: String) async {
        guard take(), scope.pairs.contains(where: { $0.employee.utf8.elementsEqual(id.utf8) }),
              case let .rows(page) = await call(.history(id)), current else { stop(); return }
        employee = id
        rows = page
        phase = .active
    }

    /// False means inconclusive, not safe to retry.
    func logoutAll() async -> Bool {
        defer { stop() }
        guard take(), case .loggedOut = await call(.logoutAll) else { return false }
        return true
    }
}

extension ReadClient {
    @MainActor private final class Link {
        weak var client: ReadClient?
    }

    /// Inputs must come from the installed client policy and local code
    /// check, never an XPC reply, launch argument or user-writable config.
    static func connect(scope: BrokerScope, desk: Data, broker: PeerPin) -> ReadClient? {
        let link = Link()
        guard scope.valid, desk.count == 20, broker.configured,
              let channel = ClientChannel.connect(broker: broker, ended: {
                  Task { @MainActor in link.client?.stop() }
              }) else { return nil }
        let client = ReadClient(scope: scope, desk: desk, call: { await channel.call($0) },
                                sign: deviceProof, close: { channel.close() })
        link.client = client
        return client
    }

    private nonisolated static func deviceProof(_ c: BrokerConnection.Challenge) async -> Data? {
        guard !Task.isCancelled else { return nil }
        return try? TouchSigner.device.open(challenge: c.bytes, wrapped: c.wrapped, pinned: c.publicKey)
    }
}
