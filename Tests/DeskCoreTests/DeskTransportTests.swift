import CryptoKit
import Foundation
import Testing
@preconcurrency import XPC
@testable import DeskCore

private final class ResultBox: @unchecked Sendable {
    var result: xpc_object_t?
    let ready = DispatchSemaphore(value: 0)
}

private func ask(_ peer: xpc_connection_t, _ op: UInt64, _ data: Data? = nil) throws -> xpc_object_t {
    let request = xpc_dictionary_create(nil, nil, 0)
    xpc_dictionary_set_uint64(request, "op", op)
    if let data { data.withUnsafeBytes { xpc_dictionary_set_data(request, "value", $0.baseAddress, $0.count) } }
    let box = ResultBox()
    xpc_connection_send_message_with_reply(peer, request, .global()) {
        box.result = $0
        box.ready.signal()
    }
    try #require(box.ready.wait(timeout: .now() + 3) == .success)
    return try #require(box.result)
}

@Test func deskTransport() throws {
    let key = P256.Signing.PrivateKey()
    let hash = Data(repeating: 4, count: 20)
    let b = DeskBinding(scope: .init(installation: "i", generation: "g", owner: "o",
                                     pairs: [.init(home: "h", employee: "e")]),
                        publicKey: key.publicKey.x963Representation, wrapped: Data([1]), peer: hash)
    for mode in ["ok", "arm", "peer", "final"] {
        let listener = xpc_connection_create(nil, nil)
        var checks = 0
        let service = BrokerListener(arm: { _ in mode != "arm" }, verify: { _ in
            checks += 1
            return mode == "peer" || (mode == "final" && checks == 2) ? nil : hash
        }, policy: { b.scope }, load: { b }, exchange: { _, _ in nil })
        service.start(listener)
        defer { xpc_connection_cancel(listener) }
        func client(_ ended: DispatchSemaphore? = nil) -> xpc_connection_t {
            let c = xpc_connection_create_from_endpoint(xpc_endpoint_create(listener))
            xpc_connection_set_event_handler(c) { _ in ended?.signal() }
            xpc_connection_activate(c)
            return c
        }
        let a = client()
        defer { xpc_connection_cancel(a) }
        let first = try ask(a, 1)
        if mode != "ok" {
            #expect(xpc_get_type(first) == XPC_TYPE_ERROR)
            continue
        }
        func open(_ c: xpc_connection_t, _ challenge: xpc_object_t) throws {
            try #require(xpc_get_type(challenge) == XPC_TYPE_DICTIONARY)
            var n = 0
            let p = try #require(xpc_dictionary_get_data(challenge, "challenge", &n))
            let proof = try key.signature(for: Data(bytes: p, count: n)).derRepresentation
            let result = try ask(c, 2, proof)
            try #require(xpc_get_type(result) == XPC_TYPE_DICTIONARY)
            #expect(xpc_dictionary_get_uint64(result, "op") == 2)
        }
        try open(a, first)
        let ended = DispatchSemaphore(value: 0)
        let sibling = client(ended)
        defer { xpc_connection_cancel(sibling) }
        try open(sibling, ask(sibling, 1))
        let logout = try ask(a, 4)
        try #require(xpc_get_type(logout) == XPC_TYPE_DICTIONARY)
        #expect(xpc_dictionary_get_uint64(logout, "op") == 4)
        #expect(ended.wait(timeout: .now() + 3) == .success)
        #expect(xpc_get_type(try ask(sibling, 4)) == XPC_TYPE_ERROR)
        let next = client()
        defer { xpc_connection_cancel(next) }
        try open(next, ask(next, 1))
        #expect(xpc_get_type(try ask(next, 1)) == XPC_TYPE_ERROR)
    }
}
