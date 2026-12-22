import Foundation
import Testing
@testable import DeskCore

@Test func installedPolicy() throws {
    let child = Data(repeating: 1, count: 20).base64EncodedString()
    let desk = Data(repeating: 2, count: 20).base64EncodedString()
    let canonical = """
    {"consumer":{"executable":"/consumer","hashes":["\(child)"],"uid":500},"desk":{"executable":"/desk","hashes":["\(desk)"],"uid":501},"scope":{"generation":"g","installation":"i","owner":"o","pairs":[{"employee":"e","home":"h"}]},"state":"/state","version":1}
    """
    func parse(_ s: String, uid: uid_t = 500) -> BrokerService? {
        BrokerPolicy.decode(Data(s.utf8), real: uid, effective: uid)
    }
    let service = try #require(parse(canonical))
    #expect(service.desk.executable == "/desk")
    #expect(service.consumer.executable == "/consumer")
    #expect(service.state == "/state")
    #expect(service.scope.owner == "o")
    #expect(parse(canonical, uid: 501) == nil)
    #expect(parse(canonical + String(repeating: " ", count: 65536)) == nil)
    for (old, new) in [
        ("version\":1", "version\":2"),
        ("version\":1", "version\":1,\"version\":1"),
        ("version\":1", "version\":1,\"extra\":1"),
        ("version\":1", "version\":1.0"),
        ("/state", "state"), ("/state", "/../state"), ("/desk", "/dësk"), ("/consumer", "/c/../consumer"),
        ("\(desk)", "\(desk)\",\"\(desk)"), ("501", "500")
    ] {
        #expect(parse(canonical.replacingOccurrences(of: old, with: new)) == nil, "\(new)")
    }
    // Well-formed, canonical but over the size limit.
    let many = (0..<2000).map { "{\"employee\":\"e\($0)\",\"home\":\"h\($0)\"}" }
    let large = canonical.replacingOccurrences(of: "{\"employee\":\"e\",\"home\":\"h\"}", with: many.joined(separator: ","))
    #expect(large.utf8.count > 65536)
    #expect(parse(large) == nil)
}
