import Foundation

public enum ComposerAction: Equatable {
    case send, inputMethod
    case replace(NSRange, String, NSRange)
}

public enum Markdown {
    public static func enter(_ text: String, selection: NSRange, shift: Bool = false, command: Bool = false,
                             marked: Bool = false) -> ComposerAction {
        guard !marked, Range(selection, in: text) != nil else { return .inputMethod }
        if command { return .send }
        func insert(_ value: String, into range: NSRange) -> ComposerAction {
            .replace(range, value, NSRange(location: range.location + value.utf16.count, length: 0))
        }
        let source = text as NSString
        var start = 0, end = 0
        source.getLineStart(&start, end: nil, contentsEnd: &end,
                            for: NSRange(location: selection.location, length: 0))
        let line = source.substring(with: NSRange(location: start, length: end - start))
        let prior = source.substring(to: start).split(whereSeparator: \.isNewline)
        if shift || prior.filter({ $0.hasPrefix("```") }).count % 2 == 1 || line.hasPrefix("```") {
            return insert("\n", into: selection)
        }
        guard let match = line.prefixMatch(of: #/^( *)([0-9]{1,9}\.|[-*+]) /#) else { return .send }
        let prefix = match.0.utf16.count
        guard selection.location >= start + prefix else { return insert("\n", into: selection) }
        if line[match.range.upperBound...].allSatisfy(\.isWhitespace) {
            return insert("", into: NSRange(location: start, length: end - start))
        }
        let marker = Int(match.2.dropLast()).map { "\($0 + 1)." } ?? String(match.2)
        return insert("\n" + match.1 + marker + " ", into: selection)
    }

    public static func wrap(_ text: String, selection: NSRange, marker: String) -> ComposerAction {
        guard let range = Range(selection, in: text) else { return .inputMethod }
        let selected = NSRange(location: selection.location + marker.utf16.count, length: selection.length)
        return .replace(selection, marker + text[range] + marker, selected)
    }

    // Construct only literal characters and presentation intents. Never
    // attach an action, image, URL attribute or interpreted HTML.
    public static func render(_ text: String) -> AttributedString {
        var result = AttributedString()
        func append(_ value: String, _ style: InlinePresentationIntent? = nil) {
            var part = AttributedString(value)
            part.inlinePresentationIntent = style
            result.append(part)
        }
        var fenced = false, first = true
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            if raw.hasPrefix("```") { fenced.toggle(); continue }
            if !first { append("\n") }
            first = false
            if fenced { append(String(raw), .code); continue }
            var line = raw
            if let bullet = line.prefixMatch(of: #/^( *)[-*+] /#) {
                append(bullet.1 + "• ")
                line = line[bullet.range.upperBound...]
            }
            var cursor = line.startIndex
            for item in line.matches(of: /`([^`]+)`|\*\*([^*]+)\*\*|\*([^*]+)\*|\[([^\[\]]+)\]\(([^)]+)\)/) {
                append(String(line[cursor..<item.range.lowerBound]))
                if let code = item.1 { append(String(code), .code) }
                else if let bold = item.2 { append(String(bold), .stronglyEmphasized) }
                else if let italic = item.3 { append(String(italic), .emphasized) }
                else if let label = item.4, let url = item.5 { append("\(label) (\(url))") }
                cursor = item.range.upperBound
            }
            append(String(line[cursor...]))
        }
        return result
    }
}
