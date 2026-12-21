import Foundation
import Testing
@testable import DeskCore

private func directory(_ query: String, more: Bool = false) throws -> EmployeeDirectory {
    let people = try JSONDecoder().decode([ChatEmployee].self, from: Data("""
    [{"id":"one","name":"Renée","route":"configured"},
     {"id":"two","name":"Ash","route":"configured","processing":{"state":"queued","message_id":"msg"}},
     {"id":"three","name":"Ash","route":"unavailable"}]
    """.utf8))
    return EmployeeDirectory(people, query: query, more: more, unread: ["two"])
}

@Test func jumpByNameOnly() throws {
    #expect(try directory("  ENEe ").jump == "one")
    #expect(try directory("one").rows.isEmpty)
    #expect(try directory("   ").rows.map(\.id) == ["one","two","three"])
    #expect(try directory("Ren", more: true).jump == nil)
}

@Test func duplicateNamesRequireExplicitChoice() throws {
    let matches = try directory("ash")
    #expect(matches.rows.map(\.id) == ["two","three"])
    #expect(matches.jump == nil)
    #expect(matches.rows.map(\.detail) == ["two","three"])
    #expect(try directory("ren").rows.first?.detail == nil)
}

@Test func unreadAndTypingStayWithIdentity() throws {
    let matches = try directory("")
    #expect(matches.rows.map(\.unread) == [false,true,false])
    #expect(matches.rows[1].person.typing(at: .now) != nil)
    #expect(matches.jump == nil)
}

@Test func localDMOrder() throws {
    let people = try directory("").rows.map(\.person)
    let initial = DMOrder(people, saved: Data())
    let moved = initial.moving(IndexSet(integer: 2), to: 0)
    let restored = DMOrder(people, saved: moved)
    #expect(restored.people.map(\.id) == ["three", "one", "two"])
    let partial = DMOrder(Array(people.prefix(2)), saved: moved)
    let changed = partial.moving(IndexSet(integer: 0), to: 2)
    #expect(DMOrder(people, saved: changed).people.map(\.id) == ["three", "two", "one"])
}

@Test func newDMsAppendInArrivalOrder() throws {
    let people = try directory("").rows.map(\.person)
    let first = DMOrder([people[2]], saved: Data("invalid".utf8))
    let next = DMOrder([people[1], people[2]], saved: first.data)
    #expect(DMOrder(people, saved: next.data).people.map(\.id) == ["three", "two", "one"])
}
