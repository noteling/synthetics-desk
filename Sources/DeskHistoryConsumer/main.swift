import Foundation
import Darwin
import HistoryTransport

private func denial(_ data: Data) -> Data? {
    var parser = HistoryParser(bytes: Array(data)[...])
    var missing: Set<String> = ["v", "op", "request", "installation", "generation",
                                "owner", "home", "employee"]
    var echo: [String:String] = [:]
    guard parser.take("{") else { return nil }
    repeat {
        guard let key = parser.string(), missing.remove(key) != nil,
              parser.take(":"), let value = parser.string(),
              (1...256).contains(value.utf8.count),
              value.utf8.allSatisfy({ (32...126).contains($0) }) else { return nil }
        echo[key] = value
    } while parser.take(",")
    guard missing.isEmpty, parser.take("}") else { return nil }
    parser.whitespace()
    guard parser.bytes.isEmpty, echo["v"] == "1", echo["op"] == "history",
          let id = echo["request"], UUID(uuidString: id)?.uuidString.lowercased() == id
    else { return nil }

    // A request is not an assignment. No provisioned authority or protected
    // source yet; never touch a home, load a policy from the caller or return rows.
    echo["status"] = "denied"
    return try? JSONEncoder().encode(echo)
}

// Local watchdog only. The broker owns the end-to-end deadline from before spawn.
private func run() -> Bool {
    defer { close(3) }
    guard let channel = HistoryFrame(3, .now + .seconds(5)),
          let request = channel.readFrame(), let reply = denial(request) else { return false }
    return channel.sendFrame(reply)
}

exit(run() ? EXIT_SUCCESS : EXIT_FAILURE)
