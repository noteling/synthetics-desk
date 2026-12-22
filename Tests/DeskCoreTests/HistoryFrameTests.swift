import Foundation
import Testing
@testable import DeskCore

private func sockets(_ test: (Int32,Int32) -> Void) throws {
    var fds: [Int32] = [-1,-1]
    try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
    defer { for fd in fds { close(fd) } }
    test(fds[0], fds[1])
}

@Test func historyFrameExchange() throws {
    try sockets { client, server in
        let response: [UInt8] = [0,0,0,2,7,8]
        #expect(write(server, response, response.count) == response.count)
        #expect(shutdown(server, SHUT_WR) == 0)
        #expect(HistoryFrame.exchange(client, Data([9]), .now + .seconds(2)) == Data([7,8]))
        var buffer = [UInt8](repeating: 0, count: 5)
        #expect(recv(server, &buffer, 5, MSG_DONTWAIT) == 5)
        #expect(buffer == [0,0,0,1,9])
        #expect(recv(server, &buffer, 1, MSG_DONTWAIT) == 0)
    }
}

@Test func historyFrameReject() throws {
    for response: [UInt8] in [[], [0,0], [0,0,0,0], [0,0,0,2,1], [0,0,0,1,1,2]] {
        try sockets { client, server in
            if !response.isEmpty { #expect(write(server, response, response.count) == response.count) }
            #expect(shutdown(server, SHUT_WR) == 0)
            #expect(HistoryFrame.exchange(client, Data([1]), .now + .seconds(2)) == nil)
        }
    }
    try sockets { client, server in
        var byte: UInt8 = 0
        #expect(HistoryFrame.exchange(client, Data([1]), .now) == nil)
        #expect(HistoryFrame.exchange(client, Data(), .now + .seconds(1)) == nil)
        #expect(HistoryFrame.exchange(client, Data(count: HistoryWire.limit + 1), .now + .seconds(1)) == nil)
        #expect(recv(server, &byte, 1, MSG_DONTWAIT) == -1)
        #expect(errno == EAGAIN)
    }
    try sockets { client, server in
        #expect(HistoryFrame.exchange(client, Data([1]), .now + .milliseconds(30)) == nil)
    }
}

@Test func historyFrameLength() {
    #expect(HistoryFrame.length([0,16,0,0]) == HistoryWire.limit)
    #expect(HistoryFrame.length([0,16,0,1]) == nil)
    #expect(HistoryFrame.length([0,0,0,0]) == nil)
}

@Test func historyFrameBackpressure() throws {
    try sockets { client, _ in
        // Safety net for the regression: Darwin send may block despite MSG_DONTWAIT.
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        #expect(setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0)
        let start = ContinuousClock.now
        #expect(HistoryFrame.exchange(client, Data(count: HistoryWire.limit), start + .milliseconds(100)) == nil)
        #expect(fcntl(client, F_GETFL) & O_NONBLOCK != 0)
        #expect(ContinuousClock.now < start + .seconds(1))
    }
}
