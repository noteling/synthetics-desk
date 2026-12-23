import Foundation
import Testing
import XPC
@testable import DeskCore

private func encoded(_ response: DeskResponse) -> xpc_object_t {
    let message = xpc_dictionary_create(nil, nil, 0)
    response.write(to: message)
    return message
}

@Test func clientCodec() throws {
    let row = HistoryRow(direction: "owner", text: "hello\0☃")
    let rows = [row, HistoryRow(direction: "employee", text: "")]
    let challenge = BrokerConnection.Challenge(publicKey: Data(count: 65), wrapped: Data([0]), bytes: Data([1]))
    let pairs: [(DeskRequest, DeskResponse)] = [(.begin, .challenge(challenge)), (.finish(Data([0])), .opened),
                                                (.history("employee"), .rows(rows)), (.logoutAll, .loggedOut)]
    for (request, response) in pairs {
        let wire = try #require(request.message())
        #expect(DeskRequest(wire) == request)
        let reply = encoded(response)
        for (other, _) in pairs {
            #expect(DeskResponse(reply, for: other) == (other == request ? response : nil))
        }
        xpc_dictionary_set_bool(reply, "extra", true)
        #expect(DeskResponse(reply, for: request) == nil)
    }
    for bad in [DeskRequest.finish(Data()), .finish(Data(count: 73)), .history(""), .history("K")] {
        #expect(bad.message() == nil)
    }
    let read = DeskRequest.history("e")
    #expect(DeskResponse(encoded(.rows([])), for: read) == .rows([]))
    for bad in [[HistoryRow(direction: "system", text: "")], Array(repeating: row, count: 101),
                Array(repeating: HistoryRow(direction: "owner", text: String(repeating: "x", count: 530000)), count: 2)] {
        #expect(DeskResponse(encoded(.rows(bad)), for: read) == nil)
    }
    let reply = encoded(.rows(rows))
    let list = try #require(xpc_dictionary_get_value(reply, "rows"))
    let item = xpc_array_get_value(list, 0)
    var invalid: UInt8 = 255
    xpc_dictionary_set_data(item, "text", &invalid, 1)
    #expect(DeskResponse(reply, for: read) == nil)
    xpc_dictionary_set_string(item, "text", "")
    #expect(DeskResponse(reply, for: read) == nil)
    xpc_dictionary_set_data(item, "text", &invalid, 0)
    xpc_dictionary_set_bool(item, "extra", true)
    #expect(DeskResponse(reply, for: read) == nil)
    xpc_dictionary_set_bool(reply, "rows", true)
    #expect(DeskResponse(reply, for: read) == nil)
    let begin = encoded(.challenge(challenge))
    xpc_dictionary_set_data(begin, "wrapped", &invalid, 0)
    #expect(DeskResponse(begin, for: .begin) == nil)
}
