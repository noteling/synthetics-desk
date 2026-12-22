import Darwin
import Foundation
import Testing
@testable import DeskCore

@Test func installPathPolicy() {
    let user: uid_t = 501
    func ok(_ mode: mode_t, _ uid: uid_t = 0, _ links: nlink_t = 1,
            _ kind: InstallPath.Kind = .binary) -> Bool {
        InstallPath.allowed(mode, uid, links, kind, root: 0, service: user)
    }
    #expect(ok(S_IFREG | 0o755))
    #expect(!ok(S_IFREG | 0o755, user))
    #expect(!ok(S_IFREG | 0o4755))
    #expect(!ok(S_IFREG | 0o775))
    #expect(!ok(S_IFREG | 0o757))
    #expect(!ok(S_IFREG | 0o644))
    #expect(!ok(S_IFREG | 0o755, 0, 2))
    #expect(!ok(S_IFDIR | 0o755))
    #expect(ok(S_IFREG | 0o640, 0, 1, .policy))
    #expect(!ok(S_IFREG | 0o660, 0, 1, .policy))
    #expect(ok(S_IFDIR | 0o700, user, 2, .state))
    #expect(!ok(S_IFDIR | 0o700, 0, 2, .state))
    #expect(!ok(S_IFDIR | 0o701, user, 2, .state))
    #expect(!ok(S_IFREG | 0o700, user, 1, .state))
    #expect(!ok(S_IFDIR | 0o755, user, 2, .ancestor))
    #expect(!ok(S_IFDIR | 0o775, 0, 2, .ancestor))
}

@Test func installPathTraversal() throws {
    let dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent(UUID().uuidString)
    let base = dir.path
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    try #require(Darwin.chmod(base, 0o700) == 0)
    let uid = geteuid()
    let root = open(base, O_RDONLY | O_DIRECTORY)
    try #require(root >= 0)
    defer { close(root) }
    let sub = base + "/bin"
    try #require(mkdir(sub, 0o700) == 0)
    try #require(chmod(sub, 0o755) == 0)
    let file = sub + "/app"
    try Data("test".utf8).write(to: URL(fileURLWithPath: file))
    try #require(chmod(file, 0o755) == 0)
    try #require(symlink(sub, base + "/alias") == 0)
    try #require(symlink(file, sub + "/link") == 0)
    func valid(_ path: String) -> Bool {
        guard let fd = InstallPath.walk(root, path, .binary, root: uid, service: uid) else { return false }
        defer { close(fd) }
        return fcntl(fd, F_GETFD) & FD_CLOEXEC != 0
    }
    #expect(valid("/bin/app"))
    for path in ["bin/app", "xbin/app", "/bin/./app", "/bin/../bin/app", "/bin//app", "/bin/app\0x",
                 "/alias/app", "/bin/link", "/bin/app/", "/bin", "/"] {
        #expect(!valid(path))
    }
    try #require(chmod(sub, 0o777) == 0)
    #expect(!valid("/bin/app"))
    try #require(chmod(sub, 0o755) == 0)
    let chmod = Process()
    chmod.executableURL = URL(fileURLWithPath: "/bin/chmod")
    chmod.arguments = ["+a", "everyone allow read", file]
    try chmod.run()
    chmod.waitUntilExit()
    try #require(chmod.terminationStatus == 0)
    #expect(!valid("/bin/app"))
}
