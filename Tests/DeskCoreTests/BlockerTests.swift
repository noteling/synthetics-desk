import Foundation
import Testing
@testable import DeskCore

@Test func blockerFilters() throws {
    let snapshot = try BlockerSnapshot.sample()
    #expect(snapshot.as_of == "2026-12-01T14:00:00Z")
    #expect(snapshot.people == ["Ash", "Lee"])
    let rows = snapshot.rows(.all)
    #expect(rows.map(\.employee) == ["Fern", "Ash", "Fern"])
    #expect(rows.first?.ref.project == "planning")
    #expect(rows.first?.waitStart == "Unknown")
    #expect(rows.first?.on_whom == ["Ash", "Lee"])
    #expect(rows.dropFirst().first?.wake_at == "2026-12-02T08:00:00Z")
    #expect(snapshot.rows(.scheduled).map(\.id) == ["fern:work-a", "ash:work-b"])
    #expect(snapshot.rows(.person("Lee")).map(\.id) == ["fern:work-a", "fern:work-c"])
    #expect(snapshot.rows(.person("Ash")).map(\.title) == ["Publish the schedule"])
    #expect(snapshot.rows(.unassigned).map(\.title) == ["Check the export"])
    #expect(snapshot.rows(.person("Le")).isEmpty)
}

@Test func blockerShape() throws {
    let row = #"{"id":"f:a","employee":"Fern","home":"f","title":"Test","ref":{"kind":"work","id":"a"},"since":"2026-11-01T12:00:00Z"}"#
    func read(_ rows: String) throws -> BlockerSnapshot {
        try BlockerSnapshot(data: Data("{\"blockers\":[\(rows)]}".utf8))
    }
    #expect(try read("").rows(.all).isEmpty)
    let snapshot = try read(row)
    #expect(snapshot.rows(.unassigned).first?.waitStart == "2026-11-01T12:00:00Z")
    #expect(snapshot.people.isEmpty)
    #expect(snapshot.rows(.person("Fern")).isEmpty)
    for bad in [row + "," + row, row.replacingOccurrences(of: "work", with: "question"),
                row.replacingOccurrences(of: "f:a", with: "")] {
        #expect(throws: DecodingError.self) { _ = try read(bad) }
    }
}
