import Foundation
import ImageIO

/// Snapshot at selection: never reopen the original path on send or retry.
public struct DraftFile: Sendable {
    public static let limit = 10 * 1024 * 1024
    public let name: String
    public let bytes: Data
    public let mime: String

    private struct Refusal: LocalizedError {
        let reason: String
        init(_ reason: String) { self.reason = reason }
        var errorDescription: String? { reason }
    }

    static func safe(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 160 &&
              !name.contains("/") && !name.contains("\\") &&
              name.rangeOfCharacter(from: .controlCharacters) == nil
    }

    public init(name: String, bytes: Data) throws {
        guard !bytes.isEmpty else { throw Refusal("This file is empty.") }
        guard bytes.count <= Self.limit else { throw Refusal("Choose a file of 10 MiB or less.") }
        guard Self.safe(name) else {
            throw Refusal("Rename this file with a short, plain filename.")
        }
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "txt", "md", "csv":
            guard let text = String(data: bytes, encoding: .utf8),
                  text.rangeOfCharacter(from: Self.unsafeText) == nil else {
                throw Refusal("Use UTF-8 text without control characters.")
            }
            mime = ext == "txt" ? "text/plain" : ext == "md" ? "text/markdown" : "text/csv"
        case "pdf":
            // Opaque download only. Check envelope, not document structure.
            let end = bytes.reversed().drop(while: { [9,10,12,13,32].contains($0) })
            guard bytes.starts(with: "%PDF-".utf8), end.starts(with: "FOE%%".utf8) else {
                throw Refusal("Choose a complete PDF file.")
            }
            mime = "application/pdf"
        case "png", "jpg", "jpeg":
            try Self.validateImage(bytes, png: ext == "png")
            mime = ext == "png" ? "image/png" : "image/jpeg"
        default:
            throw Refusal("Choose PNG, JPEG, TXT, MD, CSV or PDF.")
        }
        self.name = name
        self.bytes = bytes
    }

    private static let unsafeText: CharacterSet = {
        var set = CharacterSet(charactersIn: "\u{0}"..."\u{1f}")
        set.insert(charactersIn: "\u{7f}"..."\u{9f}")
        set.remove(charactersIn: "\t\n\r")
        return set
    }()

    private static func validateImage(_ bytes: Data, png: Bool) throws {
        let invalid = Refusal("Choose a valid image matching its filename.")
        let signature: [UInt8] = png ? [137,80,78,71,13,10,26,10] : [255,216,255]
        guard bytes.starts(with: signature),
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              CGImageSourceGetType(source) as String? == (png ? "public.png" : "public.jpeg"),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int,
              let h = info[kCGImagePropertyPixelHeight] as? Int else { throw invalid }
        guard w > 0, h > 0, w < 10000, h < 10000,
              w + h <= 10000, max(w,h) <= 20 * min(w,h) else {
            throw Refusal("Reduce image dimensions: width + height up to 10,000 pixels, ratio up to 20:1.")
        }
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard CGImageSourceCreateImageAtIndex(source, 0, options) != nil,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { throw invalid }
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
        return try DraftFile(local: url)
    }
}
