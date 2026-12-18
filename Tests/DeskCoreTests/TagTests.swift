import Testing
@testable import DeskCore

@Test func tagSample() throws {
    let sample = try TaggedFeed.load()
    #expect(sample.notices.map(\.title) == ["Report delivered", "Two late submissions"])
    #expect(sample.notices.map(\.source) == [.done, .topic])
    #expect(sample.suggestions.map(\.title) == ["Add a summary?"])
    #expect(sample.suggestions.first?.id == "q1")
}

@Test func tagExact() {
    func title(_ text: String, _ source: TaggedFeed.Source = .topic) -> String? {
        TaggedFeed.Entry(id: "a", author: "Fern", source: source, text: text).title
    }
    #expect(title("[notice] Update\nprivate detail") == "Update")
    #expect(title("[suggest] Check?", .question) == "Check?")
    #expect(title("[notice] Update", .question) == nil)
    #expect(title("[suggest] Check?") == nil)
    for text in [" [notice] X", "[Notice] X", "FYI [notice] X", "[notice]X",
                 "[notice] ", "[notice]   ", "[notice] [suggest] X", "[notice] [notice] X",
                 "[notice]\nX", "Report delivered"] {
        #expect(title(text) == nil)
    }
}

@Test func tagLimit() {
    let rows = (0...50).map { TaggedFeed.Entry(id: String($0), author: "Fern", source: .done, text: "Result") }
    let feed = TaggedFeed(entries: [.init(id: "x", author: "A", source: .topic, text: "untagged")] + rows +
                          [.init(id: "q", author: "A", source: .question, text: "[suggest] Try?")])
    #expect(feed.notices.map(\.id) == rows.prefix(50).map(\.id))
    #expect(feed.suggestions.count == 1)
}
