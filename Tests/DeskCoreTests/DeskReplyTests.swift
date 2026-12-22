import Foundation
import Testing
import XPC
@testable import DeskCore

@Test func deskReply() throws {
    func response(_ value: DeskResponse, _ op: UInt64, _ fields: Int) -> xpc_object_t {
        let reply = xpc_dictionary_create(nil, nil, 0)
        value.write(to: reply)
        #expect(xpc_dictionary_get_uint64(reply, "op") == op)
        #expect(xpc_dictionary_get_count(reply) == fields)
        return reply
    }
    func bytes(_ dict: xpc_object_t, _ name: String) throws -> Data {
        let data = try #require(xpc_dictionary_get_value(dict, name))
        #expect(xpc_get_type(data) == XPC_TYPE_DATA)
        let n = xpc_data_get_length(data)
        return n == 0 ? Data() : Data(bytes: try #require(xpc_data_get_bytes_ptr(data)), count: n)
    }
    let c = BrokerConnection.Challenge(publicKey: Data([1]), wrapped: Data([0,2]), bytes: Data([3]))
    let first = response(.challenge(c), 1, 4)
    #expect(try bytes(first, "key") == c.publicKey)
    #expect(try bytes(first, "wrapped") == c.wrapped)
    #expect(try bytes(first, "challenge") == c.bytes)
    _ = response(.opened, 2, 1)
    _ = response(.loggedOut, 4, 1)
    let rows = [HistoryRow(direction: "employee", text: "a\0🌱"), HistoryRow(direction: "owner", text: "")]
    for expected in [[], rows] {
        let reply = response(.rows(expected), 3, 2)
        let list = try #require(xpc_dictionary_get_value(reply, "rows"))
        #expect(xpc_array_get_count(list) == expected.count)
        for (i, row) in expected.enumerated() {
            let item = try #require(xpc_array_get_value(list, i))
            #expect(xpc_dictionary_get_count(item) == 2)
            #expect(try bytes(item, "direction") == Data(row.direction.utf8))
            #expect(try bytes(item, "text") == Data(row.text.utf8))
        }
    }
}
