import Foundation
import XPC

extension DeskRequest {
    func message() -> xpc_object_t? {
        let dict = xpc_dictionary_create(nil, nil, 0)
        let op: UInt64
        let data: Data?
        switch self {
        case .begin: op = 1; data = nil
        case .finish(let proof): op = 2; data = proof
        case .history(let employee):
            guard employee.utf8.count <= 256 else { return nil }
            op = 3; data = Data(employee.utf8)
        case .logoutAll: op = 4; data = nil
        }
        xpc_dictionary_set_uint64(dict, "op", op)
        if let data {
            guard (1...256).contains(data.count) else { return nil }
            data.withUnsafeBytes { xpc_dictionary_set_data(dict, "value", $0.baseAddress!, $0.count) }
        }
        // Share the server's exact validation, including printable ASCII.
        return DeskRequest(dict) == self ? dict : nil
    }
}

extension DeskResponse {
    /// Decode only the pinned original reply to the sole outstanding request.
    /// The challenge must still pass matches(scope:desk:) before signing.
    init?(_ reply: xpc_object_t, for request: DeskRequest) {
        guard xpc_get_type(reply) == XPC_TYPE_DICTIONARY,
              let operation = xpc_dictionary_get_value(reply, "op"),
              xpc_get_type(operation) == XPC_TYPE_UINT64 else { return nil }
        func field(_ dict: xpc_object_t, _ name: String, _ range: ClosedRange<Int>) -> Data? {
            guard let value = xpc_dictionary_get_value(dict, name),
                  xpc_get_type(value) == XPC_TYPE_DATA else { return nil }
            let n = xpc_data_get_length(value)
            guard range.contains(n) else { return nil }
            if n == 0 { return Data() }
            guard let p = xpc_data_get_bytes_ptr(value) else { return nil }
            return Data(bytes: p, count: n)
        }
        switch (request, xpc_uint64_get_value(operation), xpc_dictionary_get_count(reply)) {
        case (.begin, 1, 4):
            guard let key = field(reply, "key", 65...65),
                  let wrapped = field(reply, "wrapped", 1...HistoryWire.limit),
                  let bytes = field(reply, "challenge", 1...HistoryWire.limit) else { return nil }
            self = .challenge(.init(publicKey: key, wrapped: wrapped, bytes: bytes))
        case (.finish, 2, 1): self = .opened
        case (.history, 3, 2):
            guard let list = xpc_dictionary_get_value(reply, "rows"),
                  xpc_get_type(list) == XPC_TYPE_ARRAY,
                  xpc_array_get_count(list) <= 100 else { return nil }
            var remaining = HistoryWire.limit
            var rows = [HistoryRow]()
            for i in 0..<xpc_array_get_count(list) {
                let item = xpc_array_get_value(list, i)
                guard xpc_get_type(item) == XPC_TYPE_DICTIONARY,
                      xpc_dictionary_get_count(item) == 2,
                      let role = field(item, "direction", 5...8),
                      let direction = String(data: role, encoding: .ascii),
                      direction == "owner" || direction == "employee",
                      role.count <= remaining,
                      let data = field(item, "text", 0...(remaining - role.count)),
                      let text = String(data: data, encoding: .utf8) else { return nil }
                remaining -= role.count + data.count
                rows.append(.init(direction: direction, text: text))
            }
            self = .rows(rows)
        case (.logoutAll, 4, 1): self = .loggedOut
        default: return nil
        }
    }
}
