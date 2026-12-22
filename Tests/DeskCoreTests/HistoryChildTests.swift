import Foundation
import Testing
import Darwin
@testable import DeskCore

private final class FixtureAnchor: NSObject {}
@Test func historyChild() throws {
    let path = Bundle(for: FixtureAnchor.self).bundleURL.deletingLastPathComponent()
        .appendingPathComponent("ConsumerFixture").path
    try #require(FileManager.default.isExecutableFile(atPath: path))
    let child = HistoryChild(executable: path)
    let sentinel = fcntl(0, F_DUPFD, 40)
    try #require((40..<256).contains(sentinel))
    defer { close(sentinel) }
    let ok = Data("A".utf8)
    #expect(child.exchange(ok, .now + .seconds(5)) == ok)
    #expect(child.exchange(Data("E".utf8), .now + .seconds(5)) == nil)
    let start = ContinuousClock.now
    #expect(child.exchange(Data("S".utf8), start + .milliseconds(250)) == nil)
    #expect(start.duration(to: .now) < .seconds(2))
    #expect(child.exchange(ok, .now) == nil)
    #expect(child.exchange(ok, .now + .seconds(5)) == ok)
}
