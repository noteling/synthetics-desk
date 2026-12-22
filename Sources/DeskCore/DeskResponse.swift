import Foundation
import XPC

extension DeskResponse {
    /// Only fresh reply dictionaries. Data, not C strings: history text
    /// may be empty or contain embedded NULs and arbitrary Unicode.
    func write(to reply: xpc_object_t) {
        func put(_ dict: xpc_object_t, _ name: String, _ bytes: Data) {
            bytes.withUnsafeBytes { buffer in
                if let address = buffer.baseAddress {
                    xpc_dictionary_set_data(dict, name, address, buffer.count)
                } else {
                    var empty: UInt8 = 0
                    xpc_dictionary_set_data(dict, name, &empty, 0)
                }
            }
        }
        switch self {
        case let .challenge(c):
            xpc_dictionary_set_uint64(reply, "op", 1)
            put(reply, "key", c.publicKey)
            put(reply, "wrapped", c.wrapped)
            put(reply, "challenge", c.bytes)
        case .opened:
            xpc_dictionary_set_uint64(reply, "op", 2)
        case let .rows(rows):
            xpc_dictionary_set_uint64(reply, "op", 3)
            let list = xpc_array_create(nil, 0)
            for row in rows {
                let item = xpc_dictionary_create(nil, nil, 0)
                put(item, "direction", Data(row.direction.utf8))
                put(item, "text", Data(row.text.utf8))
                xpc_array_append_value(list, item)
            }
            xpc_dictionary_set_value(reply, "rows", list)
        case .loggedOut:
            xpc_dictionary_set_uint64(reply, "op", 4)
        }
    }
}
