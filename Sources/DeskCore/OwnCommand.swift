import Foundation

/// Runs one `synthetics` command of the owner's and reads what it prints, for Connect and for setup.
/// Who chose the program is the caller's to check; the arguments are fixed in the app.
struct OwnCommand: Sendable {
    enum End: Equatable {
        case exit(Int32, Data)
        /// It never ran, so it can't have changed anything.
        case notStarted
        /// Too late, too much, or killed. What it did before that is unknown.
        case lost
    }

    let python, package: String
    /// Passed on, so the command still sees that it was started from an employee's session and refuses.
    var environment = ProcessInfo.processInfo.environment

    func run(_ arguments: [String], limit: TimeInterval, most: Int) async -> End {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                done.resume(returning: wait(arguments, limit: limit, most: most))
            }
        }
    }

    /// Blocks for at most `limit`, and the command never outlives it.
    private func wait(_ arguments: [String], limit: TimeInterval, most: Int) -> End {
        let task = Process(), pipe = Pipe(), ended = DispatchSemaphore(value: 0)
        task.executableURL = URL(fileURLWithPath: python)
        task.arguments = ["-m", "synthetics", "desk"] + arguments
        // `python -m` looks in the working folder first: one that only the system can write.
        task.currentDirectoryURL = URL(fileURLWithPath: "/")
        task.environment = environment.filter { !$0.key.hasPrefix("PYTHON") }.merging(["PYTHONPATH": package]) { $1 }
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        task.terminationHandler = { _ in ended.signal() }
        do { try task.run() } catch { return .notStarted } // Python moved or removed since
        try? pipe.fileHandleForWriting.close()
        let deadline = Date(timeIntervalSinceNow: limit)
        let output = Self.read(pipe.fileHandleForReading, until: deadline, most: most)
        guard let output, ended.wait(timeout: .now() + max(0, deadline.timeIntervalSinceNow)) == .success else {
            task.terminate()
            if ended.wait(timeout: .now() + 2) == .timedOut { kill(task.processIdentifier, SIGKILL) }
            return .lost
        }
        return task.terminationReason == .exit ? .exit(task.terminationStatus, output) : .lost
    }

    /// Everything up to the end of the output; nil when that is late or too much.
    private static func read(_ handle: FileHandle, until deadline: Date, most: Int) -> Data? {
        var data = Data(), chunk = [UInt8](repeating: 0, count: min(most + 1, 65536))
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
}

/// A file that decides which program Desk starts counts only while nobody but this account can write it.
enum OwnFile {
    static func isFolder(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && onlyMine(info, S_IFDIR)
    }

    /// Checked on the open file, so what was checked is what is read. O_NONBLOCK: a FIFO must not hang Desk.
    static func read(_ path: String, most: Int) -> Data? {
        let file = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        var info = stat()
        guard fstat(file, &info) == 0, onlyMine(info, S_IFREG), info.st_nlink == 1, info.st_size <= most else { return nil }
        return try? handle.read(upToCount: most)
    }

    private static func onlyMine(_ info: stat, _ kind: mode_t) -> Bool {
        info.st_mode & S_IFMT == kind && info.st_uid == getuid() && info.st_mode & 0o022 == 0
    }
}
