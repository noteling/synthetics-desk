import Foundation
import Testing
import XPC
@testable import DeskCore

@Test func strictDeskRequest() {
    func request(_ op: UInt64, _ data: Data? = nil) -> xpc_object_t {
        let message = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_uint64(message, "op", op)
        if let data {
            data.withUnsafeBytes { p in
                xpc_dictionary_set_data(message, "value", p.baseAddress!, p.count)
            }
        }
        return message
    }
    let proof = Data([0,255])
    let employee = Data(repeating: 32, count: 255) + Data([126])
    #expect(DeskRequest(request(1)) == .begin)
    #expect(DeskRequest(request(2, proof)) == .finish(proof))
    #expect(DeskRequest(request(3, employee)) == .history(String(decoding: employee, as: UTF8.self)))
    #expect(DeskRequest(request(4)) == .logoutAll)
    let extra = request(3, employee)
    xpc_dictionary_set_string(extra, "owner", "x")
    let wrong = request(2)
    xpc_dictionary_set_string(wrong, "value", "proof")
    let signed = request(1)
    xpc_dictionary_set_int64(signed, "op", 1)
    for bad in [extra, wrong, signed, xpc_bool_create(true), request(0), request(5),
                request(1, proof), request(4, proof), request(2), request(3),
                request(2, Data()), request(2, Data(count: 73)), request(3, Data()),
                request(3, employee + Data([32])), request(3, Data([31])), request(3, Data([127]))] {
        #expect(DeskRequest(bad) == nil)
    }
}
