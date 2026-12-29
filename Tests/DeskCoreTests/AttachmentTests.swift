import Foundation
import ImageIO
import Testing
@testable import DeskCore

private func check(_ name: String, _ data: Data = Data("ok".utf8)) -> String {
    do { return try DraftFile(name: name, bytes: data).mime }
    catch { return error.localizedDescription }
}

@Test func fileNames() {
    for name in ["  ", " .. ", "a:b", "a\u{2028}b", "a\u{2029}b", "../x.txt", "a\\b.md", "a:\u{301}b", "a\\\u{301}b", "a/\u{301}b", "x\u{202E}.txt", "a\n.csv", String(repeating: "é", count: 79) + ".md"] {
        #expect(check(name).contains("Rename"))
    }
    #expect(check("résumé.MD") == "text/markdown")
    for name in ["app.zip", "README", ".env", "report.docx", "vector.svg"] {
        #expect(check(name) == "application/octet-stream")
    }
}

@Test func fileLimits() {
    #expect(check("x.txt", Data()).contains("empty"))
    let limit = Data(repeating: 65, count: 10 * 1024 * 1024)
    #expect(check("x.txt", limit) == "text/plain")
    #expect(check("x.txt", limit + [65]).contains("10 MiB"))
}

@Test func fileText() {
    #expect(check("x.csv", Data("1,2\r\n3,\t4".utf8)) == "text/csv")
    for bytes: [UInt8] in [[255], [0], [27], [194, 133]] {
        #expect(check("x.txt", Data(bytes)) == "application/octet-stream")
    }
}

@Test func filePDF() {
    #expect(check("x.pdf", Data("%PDF-1.7\n%%EOF\n".utf8)) == "application/pdf")
    for text in ["%PDF-1.7", "bad%%EOF", "%PDF-1.7\n%%EOFextra"] {
        #expect(check("x.pdf", Data(text.utf8)) == "application/octet-stream")
    }
}

private func picture(_ width: Int, _ height: Int, _ type: String = "public.png") throws -> Data {
    let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let data = NSMutableData()
    let dst = try #require(CGImageDestinationCreateWithData(data, type as CFString, 1, nil))
    CGImageDestinationAddImage(dst, try #require(ctx.makeImage()), nil)
    try #require(CGImageDestinationFinalize(dst))
    return data as Data
}

@Test func fileImage() throws {
    let png = try picture(20, 1)
    let jpeg = try picture(1, 1, "public.jpeg")
    #expect(check("x.png", png) == "image/png")
    #expect(check("x.JPG", jpeg) == "image/jpeg")
    #expect(check("x.jpeg", png) == "application/octet-stream")
    #expect(check("x.png") == "application/octet-stream")
    for image in [try picture(1, 21), try picture(9501, 500)] {
        #expect(check("x.png", image) == "application/octet-stream")
    }
}

private func frames(_ count: Int) throws -> Data {
    let one = try #require(CGImageSourceCreateWithData(try picture(4, 4) as CFData, nil))
    let data = NSMutableData()
    let dst = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, count, nil))
    for _ in 0..<count { CGImageDestinationAddImageFromSource(dst, one, 0, nil) }
    try #require(CGImageDestinationFinalize(dst))
    return data as Data
}

/// The service refuses these under their own type, so they must go as a plain file, or they can't be sent at all.
@Test func whatTheServiceWouldRefuse() throws {
    let generic = "application/octet-stream"
    #expect(check("still.png", try frames(1)) == "image/png")
    #expect(check("animated.png", try frames(2)) == generic)
    for mark in ["\u{61C}", "\u{200E}", "\u{200F}", "\u{202A}", "\u{202E}", "\u{2066}", "\u{2069}"] {
        #expect(check("x.md", Data("a\(mark)b".utf8)) == generic, "\(mark.unicodeScalars.first!.value)")
    }
    for near in ["\u{61B}", "\u{200D}", "\u{2010}", "\u{2029}", "\u{202F}", "\u{2065}", "\u{206A}", "👩‍💻 مرحبا"] {
        #expect(check("x.md", Data("a\(near)b".utf8)) == "text/markdown")
    }
    for head in ["%PDF-\n", "%PDF-17\n", "%PDF-1.\n", "%PDF-1.77\n", "%PDF-x.7\n", "%PDF-1x7\n", "%PDF-1.x\n", "%PDF-1.7x"] {
        #expect(check("x.pdf", Data((head + "%%EOF").utf8)) == generic, "\(head)")
    }
    for head in ["%PDF-1.7\r", "%PDF-2.0 ", "%PDF-1.4\n"] {
        #expect(check("x.pdf", Data((head + "%%EOF").utf8)) == "application/pdf", "\(head)")
    }
}

/// The PNG variant inside iPhone apps: a CgBI chunk comes first, and the pixels have no zlib header or checksum.
private func iPhonePNG(_ png: Data) -> Data {
    func number(_ n: UInt32) -> Data { withUnsafeBytes(of: n.bigEndian) { Data($0) } }
    func chunk(_ kind: Data, _ body: Data) -> Data {
        var crc = UInt32.max
        for byte in kind + body {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = crc & 1 == 1 ? crc >> 1 ^ 0xEDB8_8320 : crc >> 1 }
        }
        return number(UInt32(body.count)) + kind + body + number(~crc)
    }
    let bytes = Data(png)
    var out = bytes.prefix(8) + chunk(Data("CgBI".utf8), Data([0x50, 0, 0x20, 2])), at = 8
    while at < bytes.count {
        let size = bytes[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }
        let kind = Data(bytes[at + 4..<at + 8]), body = Data(bytes[at + 8..<at + 8 + size])
        out += chunk(kind, kind == Data("IDAT".utf8) ? Data(body.dropFirst(2).dropLast(4)) : body)
        at += size + 12
    }
    return out
}

/// macOS opens both of these, the service refuses both. So they go as plain files, and still open when received.
@Test func picturesOnlyMacOSAccepts() throws {
    let jpeg = try picture(400, 300, "public.jpeg"), generic = "application/octet-stream"
    #expect(check("whole.jpg", jpeg) == "image/jpeg")
    let cut = Data(jpeg.dropLast(50)), phone = iPhonePNG(try picture(40, 30))
    #expect(check("cut.jpg", cut) == generic)
    #expect(check("phone.png", phone) == generic)
    #expect(try DraftFile(name: "cut.jpg", bytes: cut, declared: "image/jpeg").mime == "image/jpeg")
    #expect(try DraftFile(name: "phone.png", bytes: phone, declared: "image/png").mime == "image/png")
}

/// An employee's picture isn't held to the single-frame rule for uploads, so it must still open here.
@Test func animatedPictureStillArrives() throws {
    let file = try DraftFile(name: "a.png", bytes: try frames(2), declared: "image/png")
    #expect(file.mime == "image/png")
    #expect(try DraftFile(name: "a.png", bytes: Data("ok".utf8), declared: "image/png").mime != "image/png")
    #expect(try DraftFile(name: "a.png", bytes: try frames(1), declared: "application/octet-stream").mime
            == "application/octet-stream")
}

@Test func intakeSnapshot() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("report.md")
    try Data("first".utf8).write(to: url)
    let file = try DraftFile(local: url)
    try Data("second".utf8).write(to: url)
    #expect(file.name == "report.md")
    #expect(file.bytes == Data("first".utf8))
    let link = dir.appendingPathComponent("link.md")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
    #expect(throws: (any Error).self) { try DraftFile(local: link) }
    #expect(throws: (any Error).self) { try DraftFile(local: dir) }
    try Data(repeating: 65, count: DraftFile.limit + 1).write(to: url)
    #expect(throws: (any Error).self) { try DraftFile(local: url) }
}

@Test func captureCleanup() throws {
    let image = try picture(4, 4)
    for mode in 0...2 {
        var folder: URL?
        let result = Result {
            try DraftFile.capture { url in
                folder = url.deletingLastPathComponent()
                let attrs = try FileManager.default.attributesOfItem(atPath: folder!.path)
                #expect(attrs[.posixPermissions] as? Int == 0o700)
                try (mode == 2 ? Data("invalid".utf8) : image).write(to: url)
                return mode != 1
            }
        }
        let dir = try #require(folder)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(!FileManager.default.fileExists(atPath: dir.path))
        switch mode {
        case 0: #expect(try result.get()?.bytes == image)
        case 1: #expect(try result.get() == nil)
        default: #expect(throws: (any Error).self) { try result.get() }
        }
    }
}

@Test func localRefusalCopy() {
    #expect(check("x.txt", Data(repeating: 65, count: 10485761)) ==
        "This file is too large; choose a file of 10 MiB or less.")
    let binary = Data(repeating: 255, count: 10485760)
    #expect(check("x.zip", binary) == "application/octet-stream")
    #expect(check("x.zip", binary + [0]).contains("10 MiB"))
}

@Test func saveDoesNotInheritExecuteBits() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("existing.command")
    try Data("old".utf8).write(to: url)
    #expect(chmod(url.path, 0o755) == 0)
    let file = try DraftFile(name: "notes.txt", bytes: Data("abc".utf8))
    try file.save(to: url)
    #expect(try Data(contentsOf: url) == file.bytes)
    let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    #expect(mode == 0o600)
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["existing.command"])
}
