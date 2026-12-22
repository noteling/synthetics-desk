import Foundation
@preconcurrency import XPC

/// One per dedicated Desk listener. All callbacks and mutable state are
/// confined to queue. Never share the listener with setup or legacy clients.
final class BrokerListener: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Desk.BrokerListener")
    private let arm: (xpc_connection_t) -> Bool
    private let verify: (xpc_object_t) -> Data?
    private let policy: () -> BrokerScope?
    private let load: () -> DeskBinding?
    private let exchange: (Data, ContinuousClock.Instant) -> Data?
    private var epoch = BrokerEpoch()
    private var peers: [UUID: (xpc_connection_t, BrokerConnection)] = [:]
    private var stopped = false

    init(arm: @escaping (xpc_connection_t) -> Bool, verify: @escaping (xpc_object_t) -> Data?,
         policy: @escaping () -> BrokerScope?, load: @escaping () -> DeskBinding?,
         exchange: @escaping (Data, ContinuousClock.Instant) -> Data?) {
        self.arm = arm
        self.verify = verify
        self.policy = policy
        self.load = load
        self.exchange = exchange
    }

    func start(_ listener: xpc_connection_t) {
        xpc_connection_set_target_queue(listener, queue)
        xpc_connection_set_event_handler(listener) { [self] event in
            dispatchPrecondition(condition: .onQueue(queue))
            guard xpc_get_type(event) == XPC_TYPE_CONNECTION else {
                stopped = true
                epoch.revoke()
                retire()
                return
            }
            guard !stopped, arm(event) else { xpc_connection_cancel(event); return }
            let id = UUID()
            peers[id] = (event, BrokerConnection(epoch: epoch, policy: policy, load: load))
            xpc_connection_set_target_queue(event, queue)
            xpc_connection_set_event_handler(event) { [self] message in
                receive(message, from: id)
            }
            xpc_connection_activate(event)
        }
        xpc_connection_activate(listener)
    }

    private func receive(_ message: xpc_object_t, from id: UUID) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let (peer, state) = peers[id] else { return }
        guard xpc_get_type(message) == XPC_TYPE_DICTIONARY,
              let reply = xpc_dictionary_create_reply(message),
              state.prepare(message, reply: reply, peer: { verify(message) }, exchange: exchange)
        else {
            peers.removeValue(forKey: id)
            state.invalidate()
            xpc_connection_cancel(peer)
            return
        }
        xpc_connection_send_message(peer, reply)
        if epoch.revoked {
            retire(afterReply: id)
            epoch = BrokerEpoch()
        }
    }

    private func retire(afterReply sender: UUID? = nil) {
        for (id, (peer, state)) in peers {
            state.invalidate()
            if id == sender {
                xpc_connection_send_barrier(peer) { xpc_connection_cancel(peer) }
            } else {
                xpc_connection_cancel(peer)
            }
        }
        peers.removeAll()
    }
}
