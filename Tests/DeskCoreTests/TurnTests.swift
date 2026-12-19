import Testing
import DeskCore

@Test func turnBoundaries() {
    let sides: [ChatMessage.Direction] = [.human, .human, .employee, .employee, .human]
    let turns = sides.indices.map { sides[$0].turn(after: $0 == 0 ? nil : sides[$0 - 1]) }
    #expect(turns.map(\.header) == [true, false, true, false, true])
    #expect(turns.map(\.divider) == [false, false, true, false, true])
    #expect(turns.map(\.right) == [true, true, false, false, true])
    #expect(ChatMessage.Direction.employee.turn(after: nil).header)
}
