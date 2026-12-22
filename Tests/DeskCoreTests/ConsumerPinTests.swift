import Darwin
import Foundation
import Security
import Testing
@testable import DeskCore

private final class ConsumerAnchor: NSObject {}

@Test func consumerPin() throws {
    let fixture = Bundle(for: ConsumerAnchor.self).bundleURL.deletingLastPathComponent()
        .appendingPathComponent("ConsumerFixture")
    let parent = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: parent) }
    func signed(_ name: String, runtime: Bool) throws -> PeerPin {
        let copy = parent.appendingPathComponent(name)
        try FileManager.default.copyItem(at: fixture, to: copy)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["--force", "--sign", "-"] +
            (runtime ? ["--options", "runtime"] : []) + [copy.path]
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        var code: SecStaticCode?
        var info: CFDictionary?
        try #require(SecStaticCodeCreateWithPath(copy as CFURL, [], &code) == errSecSuccess)
        let value = try #require(code)
        try #require(SecCodeCopySigningInformation(value, [], &info) == errSecSuccess)
        let fields = try #require(info as? [String: Any])
        let hash = try #require(fields[kSecCodeInfoUnique as String] as? Data)
        return PeerPin(uid: 501, executable: copy.path, hashes: [hash])
    }
    let good = try signed("protected", runtime: true)
    let weak = try signed("ordinary", runtime: false)
    let wrong = PeerPin(uid: 501, executable: good.executable, hashes: [Data(repeating: 0, count: 20)])
    #expect(good.validConsumer(service: 501))
    #expect(!good.validConsumer(service: 502))
    #expect(!weak.validConsumer(service: 501))
    #expect(!wrong.validConsumer(service: 501))
}

@Test func anonymousPeer() throws {
    let fixture = Bundle(for: ConsumerAnchor.self).bundleURL.deletingLastPathComponent()
        .appendingPathComponent("PeerFixture")
    let parent = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: parent) }
    let copy = parent.appendingPathComponent("peer")
    try FileManager.default.copyItem(at: fixture, to: copy)
    let sign = Process()
    sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    sign.arguments = ["--force", "--sign", "-", "--options", "runtime", copy.path]
    try sign.run()
    sign.waitUntilExit()
    try #require(sign.terminationStatus == 0)
    var code: SecStaticCode?
    var info: CFDictionary?
    try #require(SecStaticCodeCreateWithPath(copy as CFURL, [], &code) == errSecSuccess)
    let value = try #require(code)
    try #require(SecCodeCopySigningInformation(value, [], &info) == errSecSuccess)
    let fields = try #require(info as? [String: Any])
    let hash = try #require(fields[kSecCodeInfoUnique as String] as? Data)
    let process = Process()
    process.executableURL = copy
    process.arguments = [hash.base64EncodedString()]
    try process.run()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
}
