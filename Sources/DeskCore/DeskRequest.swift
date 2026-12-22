import Foundation
import XPC

/// Pinned Desk endpoint only; setup has no operations here.
/// Reject the entire connection on failure, even before challenge issuance.
enum DeskRequest: Equatable {
    case begin, finish(Data), history(String), logoutAll

    init?(_ message: xpc_object_t) {
        guard xpc_get_type(message) == XPC_TYPE_DICTIONARY,
              let operation = xpc_dictionary_get_value(message, "op"),
              xpc_get_type(operation) == XPC_TYPE_UINT64 else { return nil }
        let op = xpc_uint64_get_value(operation)
        let count = xpc_dictionary_get_count(message)
        switch op {
        case 1, 4:
            guard count == 1 else { return nil }
            self = op == 1 ? .begin : .logoutAll
        case 2, 3:
            guard count == 2, let value = xpc_dictionary_get_value(message, "value"),
                  xpc_get_type(value) == XPC_TYPE_DATA else { return nil }
            let n = xpc_data_get_length(value)
            // DER P-256 proof (validated by BrokerOpen) or printable ASCII ID.
            guard (1...(op == 2 ? 72 : 256)).contains(n),
                  let bytes = xpc_data_get_bytes_ptr(value) else { return nil }
            let data = Data(bytes: bytes, count: n)
            if op == 2 {
                self = .finish(data)
            } else {
                guard data.allSatisfy({ (32...126).contains($0) }) else { return nil }
                self = .history(String(decoding: data, as: UTF8.self))
            }
        default: return nil
        }
    }
}
