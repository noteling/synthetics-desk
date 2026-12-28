import Foundation
import Testing
@testable import DeskCore

@Test func sidebarLights() throws {
    let now = Date(timeIntervalSince1970: 720)
    for (health, state, processing, question, expected) in [
        ("down", "working", "queued", "mine", "Needs you · Waiting on your answer"),
        ("down", "working", "running", "ok", "Off · Worker down"),
        ("retired", "waiting", "", "ok", "Off · Retired"),
        ("paused", "working", "queued", "ok", "Partly off · Paused"),
        ("limit", "waiting", "", "ok", "Partly off · Daily limit reached"),
        ("quarantine", "working", "", "ok", "Partly off · Routine quarantined"),
        ("route", "waiting", "", "ok", "Free · Idle · Some messages weren’t delivered"),
        ("route", "working", "", "ok", "Busy · Working · Some messages weren’t delivered"),
        ("up", "waiting", "", "not_shared", "Free · Idle · Questions not shared"),
        ("up", "waiting", "", "refused", "Status unavailable"),
        ("up", "waiting", "running", "ok", "Busy · Working for 12m"),
        ("up", "waiting", "queued", "ok", "Busy · Queued"),
        ("up", "working", "", "ok", "Busy · Working"),
        ("up", "waiting", "", "ok", "Free · Idle"),
        ("up", "waiting", "", "error", "Status unavailable"),
        ("unknown", "waiting", "", "ok", "Status unavailable"),
        ("up", "unknown", "", "ok", "Status unavailable")
    ] {
        let person = try JSONDecoder().decode(ChatEmployee.self, from: Data("""
        {"id":"a","name":"Alex","route":"configured",
         "processing":{"state":"\(processing)","message_id":"m","started_at":"1970-01-01T00:00:00Z"}}
        """.utf8))
        let mine = question == "mine"
        let inbox = try JSONDecoder().decode(Inbox.self, from: Data("""
        {"needs_you":[{"employee_id":"\(mine ? "a" : "b")","employee":"Alex","home":"h","title":"Ship?",
          "id":"one","ref":{"kind":"question","id":"q"}}],"worth_noticing":[],"blockers":[],"you_could":[],
          "questions_incomplete":\(question == "error"),
          "team":[{"employee_id":"a","employee":"Alex","state":"\(state)","health":"\(health)",
          "questions_state":"\(mine ? "ok" : question)","needs_count":\(mine ? 1 : 0)}]}
        """.utf8)).validated()
        #expect(SidebarLights(inbox).light(for: person, at: now).label == expected)
        #expect(SidebarLights(nil).light(for: person, at: now).label == "Status unavailable")
    }
}

@Test func sidebarLegend() {
    #expect(EmployeeLight.State.legend.map(\.rawValue) == ["Needs you", "Off", "Partly off", "Busy", "Free"])
}
