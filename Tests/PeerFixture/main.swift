import DeskCore
import Foundation
@preconcurrency import XPC

// Disposable hardened copy talking only to itself over an anonymous endpoint.
guard CommandLine.arguments.count == 2,
      let hash = Data(base64Encoded: CommandLine.arguments[1]) else { exit(2) }
guard let resolved = realpath(CommandLine.arguments[0], nil) else { exit(2) }
let path = String(cString: resolved)
free(resolved)
let other = Data(repeating: 0, count: 20)
let pin = PeerPin(uid: geteuid(), executable: path, hashes: [other, hash])

func check(_ message: xpc_object_t) {
    guard pin.verifiedHash(message) == hash else { exit(3) }
    for wrong in [
        PeerPin(uid: geteuid() + 1, executable: path, hashes: [hash]),
        PeerPin(uid: geteuid(), executable: path + ".copy", hashes: [hash]),
        PeerPin(uid: geteuid(), executable: path, hashes: [other])
    ] {
        guard wrong.verifiedHash(message) == nil else { exit(4) }
    }
}

alarm(5)
let listener = xpc_connection_create(nil, nil)
xpc_connection_set_event_handler(listener) { peer in
    guard xpc_get_type(peer) == XPC_TYPE_CONNECTION, pin.arm(peer) else { exit(5) }
    xpc_connection_set_event_handler(peer) { request in
        check(request)
        guard let reply = xpc_dictionary_create_reply(request) else { exit(6) }
        xpc_connection_send_message(peer, reply)
    }
    xpc_connection_activate(peer)
}
xpc_connection_activate(listener)
let client = xpc_connection_create_from_endpoint(xpc_endpoint_create(listener))
guard pin.arm(client) else { exit(7) }
xpc_connection_set_event_handler(client) { _ in exit(8) }
xpc_connection_activate(client)
let request = xpc_dictionary_create(nil, nil, 0)
guard pin.verifiedHash(request) == nil else { exit(9) }
check(xpc_connection_send_message_with_reply_sync(client, request))
exit(0)
