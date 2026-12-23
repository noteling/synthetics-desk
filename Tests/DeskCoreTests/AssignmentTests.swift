import Foundation
import Testing
import HistoryTransport
@testable import DeskCore

private let pairs: [BrokerScope.Pair] = [.init(home: "a/b", employee: "e"), .init(home: "c", employee: "f")]
private let approved = BrokerScope(installation: "i", generation: "g", owner: "o", pairs: pairs)
private let canonical = #"{"scope":{"generation":"g","installation":"i","owner":"o","pairs":[{"employee":"e","home":"a/b"},{"employee":"f","home":"c"}]},"version":1}"#

@Test func assignmentRoundTrip() {
    let raw = Data(canonical.utf8)
    #expect(HistoryAssignment.encode(approved) == raw)
    #expect(HistoryAssignment.decode(raw) == approved)
    #expect(approved.verifies(consumer: raw, broker: approved))
}

@Test func assignmentRejects() {
    for changed in [canonical + "\n", canonical.replacingOccurrences(of: "/", with: #"\/"#),
                    canonical.replacingOccurrences(of: ":1}", with: ":2}"),
                    canonical.replacingOccurrences(of: ":1}", with: #":1,"version":1}"#),
                    canonical.replacingOccurrences(of: ":1}", with: #":1,"other":0}"#),
                    canonical.replacingOccurrences(of: #""f""#, with: #""e""#),
                    canonical.replacingOccurrences(of: #""c""#, with: #""a/b""#), ""] {
        #expect(HistoryAssignment.decode(Data(changed.utf8)) == nil)
    }
    let many = (0..<2000).map { BrokerScope.Pair(home: "h\($0)", employee: "e\($0)") }
    for invalid in [[], pairs + pairs, many] {
        let s = BrokerScope(installation: "i", generation: "g", owner: "o", pairs: invalid)
        #expect(HistoryAssignment.encode(s) == nil)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = Data(#"{"scope":"#.utf8) + (try! encoder.encode(s)) + Data(#","version":1}"#.utf8)
        #expect(HistoryAssignment.decode(data) == nil)
    }
}

@Test func assignmentReadback() throws {
    let changed = BrokerScope(installation: "i", generation: "g", owner: "o", pairs: pairs.reversed())
    let raw = try #require(HistoryAssignment.encode(changed))
    #expect(!approved.verifies(consumer: raw, broker: changed))
    #expect(!approved.verifies(consumer: raw, broker: approved))
    #expect(!approved.verifies(consumer: Data(canonical.utf8), broker: changed))
}

@Test func assignmentRejectsEquivalentInvalidIDs() throws {
    // Swift compares the Kelvin sign equal to ASCII K, but only K is a valid ID.
    let ascii = BrokerScope(installation: "i", generation: "g", owner: "K", pairs: pairs)
    let invalid = BrokerScope(installation: "i", generation: "g", owner: "\u{212A}", pairs: pairs)
    let raw = try #require(HistoryAssignment.encode(ascii))
    #expect(!invalid.verifies(consumer: raw, broker: ascii))
    #expect(!ascii.verifies(consumer: raw, broker: invalid))
}
