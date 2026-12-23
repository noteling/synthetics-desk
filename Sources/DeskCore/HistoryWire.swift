import HistoryTransport
import Foundation

struct HistoryRow: Equatable {
    let direction, text: String
}

struct HistoryWire {
    static let limit = HistoryFrame.limit
    private let fields: [String:String]
    let request: Data

    init?(scope: BrokerScope, pair: BrokerScope.Pair) {
        guard scope.valid, scope.pairs.contains(pair) else { return nil }
        fields = ["v":"1", "op":"history", "request":UUID().uuidString.lowercased(),
                  "installation":scope.installation, "generation":scope.generation,
                  "owner":scope.owner, "home":pair.home, "employee":pair.employee]
        guard let encoded = try? JSONEncoder().encode(fields) else { return nil }
        request = encoded
    }

    // Denial and malformed data both terminate the session, not empty history.
    func rows(_ data: Data) -> [HistoryRow]? {
        guard data.count <= Self.limit else { return nil }
        var parser = HistoryParser(bytes: Array(data)[...])
        return parser.response(fields)
    }
}

private extension HistoryParser {
    mutating func response(_ fields: [String:String]) -> [HistoryRow]? {
        guard take("{") else { return nil }
        var remaining = fields
        remaining["status"] = "ok"
        var rows: [HistoryRow]?
        repeat {
            guard let key = string(), take(":") else { return nil }
            if key == "rows" {
                guard rows == nil, let parsed = list() else { return nil }
                rows = parsed
            } else {
                guard let expected = remaining.removeValue(forKey: key),
                      let actual = string(), actual.utf8.elementsEqual(expected.utf8) else { return nil }
            }
        } while take(",")
        guard remaining.isEmpty, take("}") else { return nil }
        whitespace()
        return bytes.isEmpty ? rows : nil
    }

    mutating func list() -> [HistoryRow]? {
        guard take("[") else { return nil }
        if take("]") { return [] }
        var rows: [HistoryRow] = []
        repeat {
            guard rows.count < 100, take("{") else { return nil }
            var row: [String:String] = [:]
            repeat {
                guard let key = string(), key == "direction" || key == "text",
                      row[key] == nil, take(":"), let value = string() else { return nil }
                row[key] = value
            } while take(",")
            guard take("}"), let direction = row["direction"],
                  direction == "owner" || direction == "employee",
                  let text = row["text"] else { return nil }
            rows.append(HistoryRow(direction: direction, text: text))
        } while take(",")
        return take("]") ? rows : nil
    }
}
