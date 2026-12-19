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
