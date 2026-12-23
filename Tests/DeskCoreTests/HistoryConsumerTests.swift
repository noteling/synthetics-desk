import Foundation
import Testing
@testable import DeskCore

private final class ConsumerAnchor: NSObject {}

@Test func historyConsumerDeniesWithoutSource() throws {
    let path = Bundle(for: ConsumerAnchor.self).bundleURL.deletingLastPathComponent()
        .appendingPathComponent("DeskHistoryConsumer").path
    try #require(FileManager.default.isExecutableFile(atPath: path))
    let child = HistoryChild(executable: path)
    let pair = BrokerScope.Pair(home: "h", employee: "e")
    let scope = BrokerScope(installation: "mac", generation: "g", owner: "K", pairs: [pair])
    let wire = try #require(HistoryWire(scope: scope, pair: pair))
    let reply = try #require(child.exchange(wire.request, .now + .seconds(5)))
    var expected = try JSONDecoder().decode([String:String].self, from: wire.request)
    expected["status"] = "denied"
    let fields = try JSONDecoder().decode([String:String].self, from: reply)
    #expect(fields == expected)
    #expect(wire.rows(reply) == nil)

    let prefix = String(decoding: wire.request.dropLast(), as: UTF8.self)
    for tail in [#", "ow\u006eer":"K"}"#, #", "extra":"x"}"#, "}{", ",}"] {
        #expect(child.exchange(Data((prefix + tail).utf8), .now + .seconds(5)) == nil)
    }
}

@Test func historyConsumerStrictRequest() throws {
    let path = Bundle(for: ConsumerAnchor.self).bundleURL.deletingLastPathComponent()
        .appendingPathComponent("DeskHistoryConsumer").path
    try #require(FileManager.default.isExecutableFile(atPath: path))
    let child = HistoryChild(executable: path)
    let request = #"{"v":"1","op":"history","request":"aaaaaaaa-0000-4000-8000-000000000001","installation":"mac1","generation":"g1","owner":"K","home":"h","employee":"e"}"#
    for (old, new) in [
        (#""1""#, "1"), ("history", "send"), ("aaaaaaaa", "AAAAAAAA"),
        ("aaaaaaaa", "bad"), ("mac1", ""), ("g1", "é"), (#""K""#, #""K""#),
        (#""h""#, #""\u007f""#), (#""e""#, #""\n""#),
        ("mac1", String(repeating:"a", count:257)), (#","home":"h""#, ""),
        (#""v":"1""#, #""v":"2""#), (#""op""#, #""unknown""#)
    ] {
        let changed = request.replacingOccurrences(of: old, with: new)
        #expect(child.exchange(Data(changed.utf8), .now + .seconds(5)) == nil)
    }
    let valid = request.replacingOccurrences(of:"mac1", with:String(repeating:"~", count:256))
    #expect(child.exchange(Data(valid.utf8), .now + .seconds(5)) != nil)
}
