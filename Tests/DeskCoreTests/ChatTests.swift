import Foundation
import Testing
@testable import DeskCore

@Test func directHistory() throws {
    let sample = try ChatSample.load()
    let roster = try sample.employees()
    #expect(roster.rows.map(\.name) == ["Fern", "Ash"])
    #expect(roster.rows.first?.route == .unavailable)
    #expect(try sample.history("ash").rows.isEmpty)
    var history = try sample.history("fern")
    #expect(history.path == "/api/v1/chat/fern/timeline")
    #expect(history.rows.first?.kind == .question)
    #expect(history.rows.first?.receipt == .unavailable)
    #expect(history.rows.first?.parent == "a")
    try history.more(using: sample.read)
    #expect(history.rows.map(\.id) == ["b", "a", "c"])
    #expect(history.rows.last?.channel == "Email")
    #expect(history.rows.last?.direction == .human)
    #expect(history.rows[1].text == "Which day?")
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
    var page = try sample.history("fern")
    let path = "/api/v1/chat/fern/timeline"
    #expect(page.path == path)
    let first = try sample.read(path)
    let older = try sample.read(path + "?older=h1")
    func reject(_ data: Data) {
        #expect(throws: ChatError.invalid) { try page.more { _ in data } }
        #expect(page.rows.map(\.id) == ["b"])
        #expect(page.older == "h1")
    }
    func changed(_ data: Data, _ from: String, _ to: String) -> Data {
        Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: from, with: to).utf8)
    }
    reject(first)
    reject(changed(older, #""c""#, #""b""#))
    reject(changed(older, "fern", "ash"))
    reject(changed(older, "h1", "t2"))
    reject(changed(older, #""c""#, #""../""#))
    reject(changed(older, "null", "\"h1\""))
    reject(changed(older, "null", "\"?bad\""))
    reject(Data())
    #expect(throws: ChatError.invalid) {
        _ = try ChatPage<ChatMessage>(path: path) { _ in changed(first, #""b""#, #""""#) }
    }
    #expect(throws: ChatError.invalid) {
        _ = try ChatPage<ChatMessage>(path: path) { _ in changed(first, #""b""#, #""é""#) }
    }
    #expect(throws: ChatError.invalid) {
        _ = try ChatPage<ChatMessage>(path: path) { _ in changed(first, #""b""#, "\"" + String(repeating: "a", count: 257) + "\"") }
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
    var end = try sample.history("ash")
    try end.more { _ in throw ChatError.invalid }
}
