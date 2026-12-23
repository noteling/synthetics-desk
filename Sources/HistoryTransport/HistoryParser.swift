import Foundation

// The grammar has fixed depth. Decode individual string literals only:
// decoding a whole object via Codable would collapse duplicate keys.
package struct HistoryParser {
    package init(bytes: ArraySlice<UInt8>) { self.bytes = bytes }
    package var bytes: ArraySlice<UInt8>

    package mutating func whitespace() {
        while let b = bytes.first, b == 32 || b == 9 || b == 10 || b == 13 {
            bytes.removeFirst()
        }
    }

    package mutating func take(_ char: Unicode.Scalar) -> Bool {
        whitespace()
        guard bytes.first == UInt8(char.value) else { return false }
        bytes.removeFirst()
        return true
    }

    package mutating func string() -> String? {
        whitespace()
        let input = bytes
        guard take("\"") else { return nil }
        while let byte = bytes.popFirst() {
            guard byte >= 32 else { return nil }
            if byte == 92 {
                guard bytes.popFirst() != nil else { return nil }
            } else if byte == 34 {
                let literal = Data(input[..<bytes.startIndex])
                return try? JSONDecoder().decode(String.self, from: literal)
            }
        }
        return nil
    }
}
