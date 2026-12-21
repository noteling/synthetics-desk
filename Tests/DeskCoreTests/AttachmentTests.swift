import Foundation
import ImageIO
import Testing
@testable import DeskCore

private func check(_ name: String, _ data: Data = Data("ok".utf8)) -> String {
    do { return try DraftFile(name: name, bytes: data).mime }
    catch { return error.localizedDescription }
}

@Test func fileNames() {
    for name in ["../x.txt", "a\\b.md", "x\u{202E}.txt", "a\n.csv", String(repeating: "é", count: 79) + ".md"] {
        #expect(check(name).contains("Rename"))
    }
    #expect(check("résumé.MD") == "text/markdown")
    #expect(check("app.zip").contains("PNG"))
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
        #expect(check("x.txt", Data(bytes)).contains("UTF-8"))
    }
}

@Test func filePDF() {
    #expect(check("x.pdf", Data("%PDF-1.7\n%%EOF\n".utf8)) == "application/pdf")
    for text in ["%PDF-1.7", "bad%%EOF", "%PDF-1.7\n%%EOFextra"] {
        #expect(check("x.pdf", Data(text.utf8)).contains("PDF file"))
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
    #expect(check("x.jpeg", png).contains("valid image"))
    #expect(check("x.png").contains("valid image"))
    for image in [try picture(1, 21), try picture(9501, 500)] {
        #expect(check("x.png", image).contains("dimensions"))
    }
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
    #expect(check("x.zip") ==
        "Desk couldn’t read this file; choose a valid PNG, JPEG, PDF, or UTF-8 TXT, Markdown or CSV file.")
}
