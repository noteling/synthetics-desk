import Foundation

/// What Connect needs from the command that setup installed. The code is good for one use within seconds:
/// it goes straight to the service and is never shown, saved or logged.
struct ConnectCode: Equatable, Sendable {
    let code: String
    let port: UInt16
}

enum ConnectFailure: Error, Equatable {
    case setup, command

    var description: String {
        switch self {
        case .setup: "Desk isn’t set up on this Mac, or its setup has changed. In Terminal, run “synthetics desk setup”, then choose Connect."
        case .command: "Desk couldn’t connect. In Terminal, run “synthetics desk setup”, then choose Connect again."
        }
    }
}

/// Runs the owner's own `synthetics desk connect` and reads one code from its pipe.
///
/// `connect.json`, written by setup, says where that command is. It decides which program Desk starts, so it
/// counts only while nobody but this account can write it. The arguments are fixed here.
public struct Connector: Sendable {
    let folder: URL
    var limit: TimeInterval = 15
    /// Passed on, so the command still sees that it was started from an employee's session and refuses.
    var environment = ProcessInfo.processInfo.environment
    static let most = 4096

    public init(app: String) {
        self.init(folder: URL.applicationSupportDirectory.appending(path: app))
    }

    init(folder: URL) { self.folder = folder }

    struct Setup: Decodable, Equatable {
        let v: Int
        let python, package, root: String
        let port: UInt16
    }

    func setup() throws -> Setup {
        var info = stat()
        func onlyMine(_ kind: mode_t) -> Bool {
            info.st_mode & S_IFMT == kind && info.st_uid == getuid() && info.st_mode & 0o022 == 0
        }
        guard lstat(folder.path, &info) == 0, onlyMine(S_IFDIR) else { throw ConnectFailure.setup }
        // Checked on the open file, so what was checked is what is read. O_NONBLOCK: a FIFO must not hang Desk.
        let file = open(folder.appending(path: "connect.json").path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { throw ConnectFailure.setup }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        guard fstat(file, &info) == 0, onlyMine(S_IFREG), info.st_nlink == 1, info.st_size <= Self.most,
              let data = try? handle.read(upToCount: Self.most),
              let setup = try? JSONDecoder().decode(Setup.self, from: data),
              setup.v == 1, setup.port > 0,
              [setup.python, setup.package, setup.root].allSatisfy({ $0.hasPrefix("/") && !$0.contains("\0") })
        else { throw ConnectFailure.setup }
        return setup
    }

    func fetch() async throws -> ConnectCode {
        try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(with: Result { try run() }) }
        }
    }

    /// Blocks for at most `limit`, and the command never outlives it.
    private func run() throws -> ConnectCode {
        let setup = try setup()
        let task = Process(), pipe = Pipe(), ended = DispatchSemaphore(value: 0)
        task.executableURL = URL(fileURLWithPath: setup.python)
        task.arguments = ["-m", "synthetics", "desk", "connect", "--root", setup.root]
        // `python -m` looks in the working folder first: one that only the system can write.
        task.currentDirectoryURL = URL(fileURLWithPath: "/")
        task.environment = environment.filter { !$0.key.hasPrefix("PYTHON") }
            .merging(["PYTHONPATH": setup.package]) { $1 }
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        task.terminationHandler = { _ in ended.signal() }
        do { try task.run() } catch { throw ConnectFailure.setup } // Python moved or removed since setup
        try? pipe.fileHandleForWriting.close()
        let deadline = Date(timeIntervalSinceNow: limit)
        let output = Self.read(pipe.fileHandleForReading, until: deadline)
        guard let output, ended.wait(timeout: .now() + max(0, deadline.timeIntervalSinceNow)) == .success else {
            task.terminate()
            if ended.wait(timeout: .now() + 2) == .timedOut { kill(task.processIdentifier, SIGKILL) }
            throw ConnectFailure.command
        }
        guard task.terminationReason == .exit, task.terminationStatus == 0,
              let code = Self.parse(output), code.port == setup.port else { throw ConnectFailure.command }
        return code
    }

    /// Everything up to the end of the output; nil when that is late or too much.
    private static func read(_ handle: FileHandle, until deadline: Date) -> Data? {
        var data = Data(), chunk = [UInt8](repeating: 0, count: most + 1)
        while true {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { return nil }
            var ready = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
            let found = poll(&ready, 1, Int32(min(left, 3600) * 1000) + 1)
            if found < 0, errno == EINTR { continue }
            guard found > 0 else { return nil }
            let count = Darwin.read(handle.fileDescriptor, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { return nil }
            if count == 0 { return data }
            data.append(contentsOf: chunk[..<count])
            guard data.count <= most else { return nil }
        }
    }

    static func parse(_ data: Data) -> ConnectCode? {
        struct Line: Decodable { let v: Int; let port: UInt16; let code: String }
        guard let keys = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?.keys,
              Set(keys) == ["v", "port", "code"],
              let line = try? JSONDecoder().decode(Line.self, from: data), line.v == 1, line.port > 0,
              line.code.wholeMatch(of: /[a-z0-9]{5}(-[a-z0-9]{5}){3}/) != nil else { return nil }
        return ConnectCode(code: line.code, port: line.port)
    }
}
