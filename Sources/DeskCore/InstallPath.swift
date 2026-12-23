import Darwin

/// Fixed installer paths only. Returned descriptor belongs to the caller.
/// Assumes trusted local volumes, root namespace and no in-place upgrades.
enum InstallPath {
    enum Kind { case ancestor, binary, policy, state }

    static func allowed(_ mode: mode_t, _ owner: uid_t, _ links: nlink_t, _ kind: Kind,
                        root: uid_t, service: uid_t) -> Bool {
        if kind == .state { return owner == service && mode == S_IFDIR | 0o700 }
        guard owner == root, mode & 0o7022 == 0 else { return false }
        if kind == .ancestor { return mode & S_IFMT == S_IFDIR }
        return mode & S_IFMT == S_IFREG && links == 1 &&
            (kind == .policy || mode & 0o111 != 0)
    }

    private static func trusted(_ fd: Int32, _ kind: Kind, root: uid_t, service: uid_t) -> Bool {
        var s = stat()
        guard fstat(fd, &s) == 0,
              allowed(s.st_mode, s.st_uid, s.st_nlink, kind, root: root, service: service)
        else { return false }
        return noExtendedACL(fd)
    }

    static func noExtendedACL(_ fd: Int32) -> Bool {
        if let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) {
            acl_free(UnsafeMutableRawPointer(acl))
            return false
        }
        return errno == ENOENT
    }

    static func acquire(_ path: String, _ kind: Kind, service: uid_t) -> Int32? {
        guard service != 0, service != .max else { return nil }
        let fd = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard trusted(fd, .ancestor, root: 0, service: service) else { return nil }
        return walk(fd, path, kind, root: 0, service: service)
    }

    // Separate for unprivileged directory fixtures.
    static func walk(_ start: Int32, _ path: String, _ kind: Kind,
                     root: uid_t, service: uid_t) -> Int32? {
        guard path.hasPrefix("/"), path.utf8.allSatisfy({ (32...126).contains($0) }) else { return nil }
        let parts = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        var parent = start
        defer { if parent != start { close(parent) } }
        for (index, name) in parts.enumerated() {
            guard !name.isEmpty, name != ".", name != ".." else { return nil }
            let role = index == parts.count - 1 ? kind : .ancestor
            let directory = role == .ancestor || role == .state
            let flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
            let fd = openat(parent, String(name), flags | (directory ? O_DIRECTORY : 0))
            guard fd >= 0 else { return nil }
            guard trusted(fd, role, root: root, service: service) else {
                close(fd)
                return nil
            }
            if index == parts.count - 1 { return fd }
            if parent != start { close(parent) }
            parent = fd
        }
        return nil
    }
}
