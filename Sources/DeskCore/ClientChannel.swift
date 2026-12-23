import Foundation
@preconcurrency import XPC

/// Transport only. One connection, one pending request, no recovery.
final class ClientChannel: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Desk.ClientChannel")
    private let connection: xpc_connection_t
    private let verify: (xpc_object_t) -> Data?
    private let ended: @Sendable () -> Void

    // Confined to queue after activation.
    private var stopped = false
    private var slice: Data?
    private var pending: CheckedContinuation<DeskResponse?, Never>?
    private var timer: Task<Void, Never>?

    static func connect(broker: PeerPin, ended: @escaping @Sendable () -> Void) -> ClientChannel? {
        let c = xpc_connection_create_mach_service("com.synthetics.desk.read.v1", nil,
                                                  UInt64(XPC_CONNECTION_MACH_SERVICE_PRIVILEGED))
        return ClientChannel(connection: c, arm: broker.arm, verify: broker.verifiedHash, ended: ended)
    }

    init?(connection: xpc_connection_t, arm: (xpc_connection_t) -> Bool,
          verify: @escaping (xpc_object_t) -> Data?, ended: @escaping @Sendable () -> Void) {
        self.connection = connection
        self.verify = verify
        self.ended = ended
        guard arm(connection) else {
            xpc_connection_set_event_handler(connection) { _ in }
            xpc_connection_cancel(connection)
            xpc_connection_activate(connection)
            return nil
        }
        xpc_connection_set_target_queue(connection, queue)
        xpc_connection_set_event_handler(connection) { [weak self] _ in self?.stop() }
        xpc_connection_activate(connection)
    }

    deinit { xpc_connection_cancel(connection) }

    func close() { queue.async { self.stop() } }

    private func stop() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !stopped else { return }
        stopped = true
        xpc_connection_cancel(connection)
        timer?.cancel()
        pending?.resume(returning: nil)
        pending = nil
        ended()
    }

    func call(_ request: DeskRequest, timeout: Duration = .seconds(10)) async -> DeskResponse? {
        let deadline = ContinuousClock.now + timeout
        return await withTaskCancellationHandler {
            let result: DeskResponse? = await withCheckedContinuation { continuation in
                queue.async { self.send(request, deadline, continuation) }
            }
            guard !Task.isCancelled, ContinuousClock.now < deadline else { close(); return nil }
            return result
        } onCancel: { self.close() }
    }

    private func send(_ request: DeskRequest, _ deadline: ContinuousClock.Instant,
                      _ continuation: CheckedContinuation<DeskResponse?, Never>) {
        guard !stopped, pending == nil, let message = request.message(), ContinuousClock.now < deadline else {
            stop()
            continuation.resume(returning: nil)
            return
        }
        pending = continuation
        timer = Task.detached { [weak self] in
            do { try await ContinuousClock().sleep(until: deadline) } catch { return }
            self?.queue.async { [weak self] in
                // A successful reply may have raced the timer.
                guard let self, self.pending != nil, self.deadline == deadline else { return }
                self.stop()
            }
        }
        self.deadline = deadline
        xpc_connection_send_message_with_reply(connection, message, queue) { [self] reply in
            guard !stopped, xpc_get_type(reply) == XPC_TYPE_DICTIONARY,
                  let actual = verify(reply), slice == nil || slice == actual,
                  let response = DeskResponse(reply, for: request),
                  ContinuousClock.now < deadline else { stop(); return }
            slice = actual
            timer?.cancel()
            pending = nil
            continuation.resume(returning: response)
        }
    }

    private var deadline: ContinuousClock.Instant?
}
