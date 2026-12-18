import Foundation
import Testing
@testable import DeskCore

@Test func directHistory() throws {
    let sample = try ChatSample.load()
    let roster = try sample.employees()
    #expect(roster.rows.map(\.name) == ["Fern", "Ash"])
    #expect(roster.rows.first?.route == .unavailable)
    #expect(try sample.threads("ash").rows.isEmpty)
    var threads = try sample.threads("fern")
    #expect(threads.rows.map(\.id) == ["slack7"])
    try threads.more(using: sample.read)
    #expect(threads.rows.map(\.id) == ["slack7", "mail7"])
    #expect(threads.older == nil)
    #expect(try sample.history("fern", "mail7").rows.first?.channel == "Email")
    var history = try sample.history("fern", "slack7")
    #expect(history.rows.first?.kind == .question)
    #expect(history.rows.first?.receipt == .unavailable)
    #expect(history.rows.first?.parent == "a")
    try history.more(using: sample.read)
    #expect(history.rows.map(\.id) == ["b", "a"])
    #expect(history.rows.last?.direction == .human)
    #expect(history.rows.last?.text == "Which day?")
    #expect(history.older == nil)
}

@Test func errorContract() throws {
    let sample = try ChatSample.load()
    for (code, expected) in [(401, ChatError.expired), (403, .disabled), (404, .missing),
                             (409, .restart), (503, .unavailable)] {
        #expect(throws: expected) { _ = try sample.read("error-\(code)") }
    }
    #expect(throws: ChatError.unavailable) { _ = try sample.read("unknown") }
    #expect(ChatError(status: 200) == .unavailable)
}

@Test func pageIsolation() throws {
    let sample = try ChatSample.load()
    var page = try sample.threads("fern")
    let path = "/api/v1/chat/fern/threads"
    #expect(page.path == path)
    let first = try sample.read(path)
    let older = try sample.read(path + "?older=t1")
    func reject(_ data: Data) {
        #expect(throws: ChatError.invalid) { try page.more { _ in data } }
        #expect(page.rows.map(\.id) == ["slack7"])
        #expect(page.older == "t1")
    }
    func changed(_ data: Data, _ from: String, _ to: String) -> Data {
        Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: from, with: to).utf8)
    }
    reject(first)
    reject(changed(older, "mail7", "slack7"))
    reject(changed(older, "fern", "ash"))
    reject(changed(older, "t1", "t2"))
    reject(changed(older, "mail7", "../"))
    reject(changed(older, "null", "\"t1\""))
    reject(changed(older, "null", "\"?bad\""))
    reject(Data())
    #expect(throws: ChatError.invalid) {
        _ = try ChatPage<ChatThread>(path: path) { _ in changed(first, "slack7", "") }
    }
    #expect(throws: ChatError.invalid) {
        _ = try ChatPage<ChatThread>(path: path) { _ in changed(first, "slack7", "é") }
    }
    #expect(throws: ChatError.invalid) {
        _ = try ChatPage<ChatThread>(path: path) { _ in changed(first, "slack7", String(repeating: "a", count: 257)) }
    }
}

@Test func pageBounds() throws {
    func load(_ count: Int, duplicate: Bool = false) throws -> ChatPage<ChatEmployee> {
        let rows = (0..<count).map { ["id": duplicate ? "x" : "e-\($0)_", "name":"A", "route":"configured"] }
        return try ChatPage(path: "list") { _ in
            try JSONSerialization.data(withJSONObject: ["path":"list", "older":"next", "rows":rows])
        }
    }
    #expect(try load(100).rows.count == 100)
    #expect(throws: ChatError.invalid) { _ = try load(101) }
    #expect(throws: ChatError.invalid) { _ = try load(0) }
    #expect(throws: ChatError.invalid) { _ = try load(2, duplicate: true) }
    var page = try load(1)
    #expect(throws: ChatError.disabled) { try page.more { _ in throw ChatError.disabled } }
    #expect(page.older == "next")
    let sample = try ChatSample.load()
    var end = try sample.threads("ash")
    try end.more { _ in throw ChatError.invalid }
}
