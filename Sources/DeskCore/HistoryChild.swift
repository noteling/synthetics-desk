import Darwin
import Foundation

/// Service only. One immutable installer-provisioned native consumer, no
/// arguments from callers. Requires sole spawning/reaping on the serial queue,
/// SIGCHLD default, and open stdio in the service. No child descendants.
struct HistoryChild {
    let executable: String

    func exchange(_ request: Data, _ deadline: ContinuousClock.Instant) -> Data? {
        var sockets: [Int32] = [-1, -1]
        guard executable.hasPrefix("/"), !executable.utf8.contains(0),
              ContinuousClock.now < deadline,
              socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else { return nil }
        let fd = sockets[0], child = sockets[1]
        defer { close(fd) }
        let pid = launch(child)
        close(child)
        guard let pid else { return nil }

        let response = HistoryFrame.exchange(fd, request, deadline)
        var status: Int32 = -1
        while true {
            let result = waitpid(pid, &status, WNOHANG)
            if result == pid {
                return status == 0 && ContinuousClock.now < deadline ? response : nil
            }
            if result < 0 {
                if errno == EINTR { continue }
                return nil // not safe to signal
            }
            guard response != nil, ContinuousClock.now < deadline else {
                // Still ours: direct unreaped child, no competing waiters.
                _ = kill(pid, SIGKILL)
                while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
                return nil
            }
            usleep(5000)
        }
    }

    private func launch(_ child: Int32) -> pid_t? {
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        guard child > 3, posix_spawn_file_actions_init(&actions) == 0 else { return nil }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawnattr_init(&attributes) == 0 else { return nil }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0,
              posix_spawn_file_actions_addchdir_np(&actions, "/") == 0,
              posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0) == 0,
              posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0) == 0,
              posix_spawn_file_actions_adddup2(&actions, 1, 2) == 0,
              posix_spawn_file_actions_adddup2(&actions, child, 3) == 0,
              let name = strdup(executable) else { return nil }
        defer { free(name) }
        var pid: pid_t = -1
        let argv: [UnsafeMutablePointer<CChar>?] = [name, nil]
        let env: [UnsafeMutablePointer<CChar>?] = [nil]
        guard posix_spawn(&pid, name, &actions, &attributes, argv, env) == 0,
              pid > 0 else { return nil }
        return pid
    }
}
