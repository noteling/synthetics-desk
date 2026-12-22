import Foundation
import Darwin

enum HistoryFrame {
    static func length(_ header: [UInt8]) -> Int? {
        guard header.count == 4 else { return nil }
        let n = header.reduce(0) { ($0 << 8) | Int($1) }
        return (1...HistoryWire.limit).contains(n) ? n : nil
    }

    /// Exclusive parent end of a disposable socketpair. Caller closes both
    /// ends in their respective processes and separately verifies child exit.
    static func exchange(_ fd: Int32, _ request: Data,
                         _ deadline: ContinuousClock.Instant) -> Data? {
        var enabled: Int32 = 1
        // MSG_DONTWAIT alone can still block on a large Darwin stream send.
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0,
              (1...HistoryWire.limit).contains(request.count),
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, 4) == 0 else { return nil }

        // Poll in short slices to recheck continuous time after sleep.
        func ready(_ events: Int16) -> Bool {
            var p = pollfd(fd: fd, events: events, revents: 0)
            while ContinuousClock.now < deadline {
                let result = poll(&p, 1, 10)
                if result < 0 { return false }
                if result > 0 {
                    return p.revents & Int16(POLLNVAL | POLLERR) == 0 &&
                        p.revents & (events | Int16(POLLHUP)) != 0 && ContinuousClock.now < deadline
                }
            }
            return false
        }

        func receive(_ count: Int) -> [UInt8]? {
            var bytes = [UInt8](repeating: 0, count: count)
            let complete = bytes.withUnsafeMutableBytes { buffer in
                var i = 0
                while i < count {
                    guard ready(Int16(POLLIN)) else { return false }
                    let n = recv(fd, buffer.baseAddress!.advanced(by: i), count - i, MSG_DONTWAIT)
                    guard n > 0 else { return false }
                    i += n
                }
                return true
            }
            return complete ? bytes : nil
        }

        var frame = withUnsafeBytes(of: UInt32(request.count).bigEndian) { Data($0) }
        frame.append(request)
        let sent = frame.withUnsafeBytes { buffer in
            var i = 0
            while i < buffer.count {
                guard ready(Int16(POLLOUT)) else { return false }
                let n = send(fd, buffer.baseAddress!.advanced(by: i), buffer.count - i, MSG_DONTWAIT)
                guard n > 0 else { return false }
                i += n
            }
            return true
        }
        var extra: UInt8 = 0
        guard sent, shutdown(fd, SHUT_WR) == 0,
              let header = receive(4), let size = length(header),
              let body = receive(size), ready(Int16(POLLIN)),
              recv(fd, &extra, 1, MSG_DONTWAIT) == 0,
              ContinuousClock.now < deadline else { return nil }
        return Data(body)
    }
}
