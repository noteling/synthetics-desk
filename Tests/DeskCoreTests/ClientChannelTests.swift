import Foundation
import Testing
@preconcurrency import XPC
@testable import DeskCore

private func signaled(_ signal: DispatchSemaphore) async -> Bool {
    await withCheckedContinuation { result in
        DispatchQueue.global().async {
            result.resume(returning: signal.wait(timeout: .now() + 2) == .success)
        }
    }
}

@Test func clientChannel() async throws {
    for mode in ["ok", "arm", "pin", "slice", "bad", "timeout", "late", "cancel", "overlap", "disconnect"] {
        let listener = xpc_connection_create(nil, nil)
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let stopped = DispatchSemaphore(value: 0)
        xpc_connection_set_event_handler(listener) { peer in
            guard xpc_get_type(peer) == XPC_TYPE_CONNECTION else { return }
            xpc_connection_set_event_handler(peer) { msg in
                guard xpc_get_type(msg) == XPC_TYPE_DICTIONARY,
                      let reply = xpc_dictionary_create_reply(msg) else { return }
                entered.signal()
                if ["cancel", "overlap", "timeout"].contains(mode) {
                    _ = release.wait(timeout: .now() + 3)
                }
                if mode == "disconnect" { xpc_connection_cancel(peer); return }
                if mode != "bad" { DeskResponse.opened.write(to: reply) }
                xpc_connection_send_message(peer, reply)
            }
            xpc_connection_activate(peer)
        }
        xpc_connection_activate(listener)
        defer { release.signal(); xpc_connection_cancel(listener) }
        var checks = 0
        let channel = ClientChannel(connection: xpc_connection_create_from_endpoint(xpc_endpoint_create(listener)),
                                    arm: { _ in mode != "arm" }, verify: { msg in
            guard xpc_dictionary_get_remote_connection(msg) != nil, mode != "pin" else { return nil }
            checks += 1
            if mode == "late" { Thread.sleep(forTimeInterval: 0.15) }
            return Data(repeating: mode == "slice" && checks > 1 ? 2 : 1, count: 20)
        }, ended: { stopped.signal() })
        if mode == "arm" { #expect(channel == nil); continue }
        let c = try #require(channel)
        let req = DeskRequest.finish(Data([1]))
        let first = Task.detached {
            await c.call(req, timeout: ["timeout", "late"].contains(mode) ? .milliseconds(80) : .seconds(2))
        }
        if mode == "cancel" || mode == "overlap" {
            try #require(await signaled(entered))
            if mode == "cancel" { first.cancel() }
            else { #expect(await c.call(req) == nil) }
        }
        if mode == "timeout" || mode == "cancel" { #expect(await signaled(stopped)) }
        let good = mode == "ok" || mode == "slice"
        #expect(await first.value == (good ? .opened : nil))
        if good { #expect(await c.call(req) == (mode == "ok" ? .opened : nil)) }
        if mode == "ok" { c.close() }
        if mode != "timeout" && mode != "cancel" { #expect(await signaled(stopped)) }
        release.signal()
        #expect(await c.call(req) == nil)
    }
}
