import Foundation
import Testing
@testable import DeskCore

private let pair = BrokerScope.Pair(home: "h", employee: "e")
private let scope = BrokerScope(installation: "mac", generation: "g", owner: "K", pairs: [pair])

@Test func historyWireRequest() throws {
    let a = try #require(HistoryWire(scope: scope, pair: pair))
    let b = try #require(HistoryWire(scope: scope, pair: pair))
    let fields = try JSONDecoder().decode([String:String].self, from: a.request)
    let id = try #require(UUID(uuidString: fields["request"] ?? ""))
    #expect(fields == ["request": id.uuidString.lowercased(), "v":"1", "op":"history",
                       "home":"h", "employee":"e", "owner":"K", "installation":"mac", "generation":"g"])
    let second = try JSONDecoder().decode([String:String].self, from: b.request)
    #expect(fields["request"] != second["request"])
    #expect(HistoryWire(scope: scope, pair: .init(home:"x", employee:"e")) == nil)
    #expect(HistoryWire(scope: .init(installation:"", generation:"g", owner:"K", pairs:[pair]), pair: pair) == nil)
}

@Test func historyWireReply() throws {
    let w = try #require(HistoryWire(scope: scope, pair: pair))
    let prefix = String(decoding: w.request.dropLast(), as: UTF8.self)
    let row = #"{"text":"\ud83d\ude00\"\\\n","direction":"owner"}"#
    func reply(_ rows: String) -> String { prefix + ",\"status\":\"ok\",\"rows\":[\(rows)]}" }
    let good = reply(row)
    func parse(_ s: String) -> [HistoryRow]? { w.rows(Data(s.utf8)) }
    #expect(parse(good) == [.init(direction:"owner", text:"😀\"\\\n")])
    #expect(parse(" \n" + reply("") + "\t") == [])
    let many = Array(repeating:row, count:100).joined(separator:",")
    #expect(parse(reply(many))?.count == 100)
    #expect(parse(reply(many + "," + row)) == nil)
    #expect(parse(reply(row.replacingOccurrences(of:"owner", with:"employee")))?.first?.direction == "employee")
    for (key,value) in try JSONDecoder().decode([String:String].self, from: w.request) {
        #expect(parse(good.replacingOccurrences(of:"\"\(value)\"", with:"\"bad\"")) == nil, "\(key)")
    }
    #expect(parse(good.replacingOccurrences(of:"\"K\"", with:"\"K\"")) == nil)
    for bad in [
        good + "{}", good + "\0", String(good.dropLast()) + ",}",
        prefix + ",\"status\":\"denied\"}", prefix + ",\"status\":\"ok\"}",
        good.replacingOccurrences(of:"\"ok\"", with:"\"denied\""),
        good.replacingOccurrences(of:"\"ok\"", with:"true"),
        good.replacingOccurrences(of:"\"rows\"", with:"\"rows\":[],\"rows\""),
        good.replacingOccurrences(of:"\"owner\":", with:#""ow\u006eer":"K","owner":"#),
        good.replacingOccurrences(of:"\"rows\":", with:"\"extra\":\"\",\"rows\":"),
        reply(row + ","), reply(row.replacingOccurrences(of:"owner", with:"admin")),
        prefix + #","rows":[]}"#, reply(#"{"text":"","direction":"owner",}"#),
        reply(#"{"text":"\ud800","direction":"owner"}"#),
        reply(#"{"text":"\x12","direction":"owner"}"#),
        reply(#"{"text":"a","te\u0078t":"a","direction":"owner"}"#),
        reply(#"{"extra":"","text":"","direction":"owner"}"#),
        reply(#"{"text":false,"direction":"owner"}"#), reply(#"{"direction":"owner"}"#),
        reply(#"{"text":"x"}"#), reply("null")
    ] { #expect(parse(bad) == nil, "\(bad)") }
    var invalid = Data(reply(#"{"direction":"owner","text":"a"}"#).utf8)
    invalid[invalid.count-5] = 255
    #expect(w.rows(invalid) == nil)
    let padded = good + String(repeating:" ", count: 1048576 - good.utf8.count)
    #expect(parse(padded)?.count == 1)
    #expect(parse(padded + " ") == nil)
}
