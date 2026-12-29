import Foundation
import ImageIO

/// Snapshot at selection: never reopen the original path on send or retry.
public struct DraftFile: Sendable {
    public static let limit = 10 * 1024 * 1024
    public let name: String
    public let bytes: Data
    public let mime: String

    private static let tooLarge = "This file is too large; choose a file of 10 MiB or less."
    private static let unsupported = "The server didn’t accept this file type."
    private static let full = "There isn’t enough attachment space in this chat; remove an older file or try a smaller one."

    // Only the upload POST distinguishes two different 413s. Never echo arbitrary server text.
    static func uploadRefusal(status: Int, body: Data) -> String? {
        if status == 415 { return unsupported }
        guard status == 413 else { return nil }
        struct Failure: Decodable { let message: String }
        switch try? JSONDecoder().decode(Failure.self, from: body).message {
        case tooLarge: return tooLarge
        case full: return full
        default: return "Try a smaller file or remove an older file to free up attachment space."
        }
    }

    private struct Refusal: LocalizedError {
        let reason: String
        init(_ reason: String) { self.reason = reason }
        var errorDescription: String? { reason }
    }

    static func safe(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !["", ".", ".."].contains(trimmed) && name.utf8.count <= 160 &&
              // By scalar: an accent after one of these makes both a single Character, which hides it.
              !name.unicodeScalars.contains { ":/\\\u{2028}\u{2029}".unicodeScalars.contains($0) } &&
              name.rangeOfCharacter(from: .controlCharacters) == nil
    }

    static let generic = "application/octet-stream"

    public init(name: String, bytes: Data) throws {
        try self.init(name: name, bytes: bytes, declared: nil)
    }

    /// `declared` is the type the service gave for a file being downloaded; nil for a file to send.
    init(name: String, bytes: Data, declared: String?) throws {
        guard !bytes.isEmpty else { throw Refusal("This file is empty.") }
        guard bytes.count <= Self.limit else { throw Refusal(Self.tooLarge) }
        guard Self.safe(name) else {
            throw Refusal("Rename this file with a short, plain filename.")
        }
        self.name = name
        self.bytes = bytes
        // A generic download stays opaque even if it looks like a known type.
        mime = declared == Self.generic ? Self.generic : Self.classify(name, bytes, sending: declared == nil)
    }

    /// Name a known type only when the service will accept it: it refuses a wrong one instead of taking it as a plain
    /// file. Same rules as synthetics/desk_content.py.
    private static func classify(_ name: String, _ bytes: Data, sending: Bool) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "txt", "md", "csv":
            guard let text = String(data: bytes, encoding: .utf8),
                  text.rangeOfCharacter(from: Self.unsafeText) == nil else {
                return generic
            }
            return ext == "txt" ? "text/plain" : ext == "md" ? "text/markdown" : "text/csv"
        case "pdf":
            // Opaque download only. Check envelope, not document structure.
            let end = bytes.reversed().drop(while: { [9,10,12,13,32].contains($0) })
            let head = Array(bytes.prefix(9)), digits = UInt8(ascii: "0")...UInt8(ascii: "9")
            guard bytes.starts(with: "%PDF-".utf8), head.count == 9, digits.contains(head[5]),
                  head[6] == UInt8(ascii: "."), digits.contains(head[7]), (9...13).contains(head[8]) || head[8] == 32,
                  end.starts(with: "FOE%%".utf8) else {
                return generic
            }
            return "application/pdf"
        case "png", "jpg", "jpeg":
            guard validImage(bytes, png: ext == "png", sending: sending) else { return generic }
            return ext == "png" ? "image/png" : "image/jpeg"
        default:
            return generic
        }
    }

    private static let unsafeText: CharacterSet = {
        var set = CharacterSet(charactersIn: "\u{0}"..."\u{1f}")
        set.insert(charactersIn: "\u{7f}"..."\u{9f}")
        set.remove(charactersIn: "\t\n\r")
        // Marks that change the reading direction.
        set.insert(charactersIn: "\u{61c}\u{200e}\u{200f}")
        set.insert(charactersIn: "\u{202a}"..."\u{202e}")
        set.insert(charactersIn: "\u{2066}"..."\u{2069}")
        return set
    }()

    private static func validImage(_ bytes: Data, png: Bool, sending: Bool) -> Bool {
        let signature: [UInt8] = png ? [137,80,78,71,13,10,26,10] : [255,216,255]
        guard bytes.starts(with: signature),
              // An iPhone app's PNG starts with another chunk. macOS reads it, the service doesn't.
              !sending || !png || Array(bytes.dropFirst(12).prefix(4)) == Array("IHDR".utf8),
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              !sending || CGImageSourceGetCount(source) == 1,
              CGImageSourceGetType(source) as String? == (png ? "public.png" : "public.jpeg"),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int,
              let h = info[kCGImagePropertyPixelHeight] as? Int else { return false }
        guard w > 0, h > 0, w < 10000, h < 10000,
              w + h <= 10000, max(w,h) <= 20 * min(w,h) else {
            return false
        }
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        // Once its properties were read, ImageIO calls a cut-off JPEG complete. To send, decode from a fresh source.
        guard let fresh = sending ? CGImageSourceCreateWithData(bytes as CFData, nil) : source,
              CGImageSourceCreateImageAtIndex(fresh, 0, options) != nil,
              CGImageSourceGetStatusAtIndex(fresh, 0) == .statusComplete else { return false }
        return true
    }
}

extension DraftFile {
    public init(local url: URL) throws {
        let unreadable = Refusal("Choose a readable local file, not a folder or link.")
        guard url.isFileURL, url.host?.isEmpty != false, !url.path.utf8.contains(0) else { throw unreadable }
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { throw unreadable }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw unreadable }
        var bytes = Data()
        while bytes.count <= Self.limit {
            guard let chunk = try file.read(upToCount: Self.limit + 1 - bytes.count), !chunk.isEmpty else { break }
            bytes.append(chunk)
        }
        try self.init(name: url.lastPathComponent, bytes: bytes)
    }

    public static func capture(_ write: (URL) throws -> Bool) throws -> DraftFile? {
        let manager = FileManager.default
        let dir = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        guard mkdir(dir.path, 0o700) == 0 else { throw Refusal("Could not prepare a private capture folder.") }
        defer { try? manager.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Screenshot.png")
        guard try write(url) else { return nil }
        let file = try DraftFile(local: url)
        guard file.mime == "image/png" else { throw Refusal("Couldn’t verify the screenshot.") }
        return file
    }
}

extension DraftFile {
    /// Save As must not inherit an existing destination's execute bits.
    /// Write a private sibling and replace the directory entry, not a link target.
    public func save(to url: URL) throws {
        guard url.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
        let temp = url.deletingLastPathComponent().appendingPathComponent(".desk-XXXXXX")
        var path = Array(temp.path.utf8CString)
        let fd = mkstemp(&path)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        do {
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try file.write(contentsOf: bytes)
            try file.close()
            guard rename(path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            unlink(path)
            throw error
        }
    }
}
