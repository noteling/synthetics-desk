import Foundation
import Testing
@testable import DeskCore

private let eastern = TimeZone(identifier: "America/New_York")!
private func snapshot(_ team: String) throws -> Inbox {
    let body = """
    {"needs_you":[
      {"employee_id":"b","employee":"Alex","home":"h","title":"Ship?","id":"one","ref":{"kind":"question","id":"q"}},
      {"employee":"Alex","home":"h2","title":"When?","id":"two","ref":{"kind":"question","id":"r"}}
    ],"worth_noticing":[],"blockers":[],"you_could":[],"team":\(team)}
    """
    return try JSONDecoder().decode(Inbox.self, from: Data(body.utf8)).validated()
}

@Test func adminAssignment() throws {
    let inbox = try snapshot(#"""
    [{"employee_id":"a","employee":"Alex","state":"new","reason":"work-secret"},
     {"employee_id":"b","employee":"Alex","state":"blocked","reason":"Waiting on you"}]
    """#)
    let rows = try #require(inbox.teamRows)
    #expect(rows.map(\.status) == ["Unknown", "Blocked · Waiting on you"])
    #expect(rows.map { $0.questions.map(\.title) } == [[], ["Ship?"]])
    #expect(inbox.remainingNeeds.map(\.title) == ["When?"])
    #expect(rows.first?.usage(in: eastern) == "Runs and usage unavailable")
}

/// Admin and Chat describe the same person in the same words.
@Test func adminSaysWhatChatSays() throws {
    let person = try JSONDecoder().decode(ChatEmployee.self, from: Data(#"{"id":"a","name":"Alex","route":"configured"}"#.utf8))
    for (reason, health, words) in [("Worker down", "down", "Off · Not running"), ("Paused", "paused", "Partly off · Paused"),
                                    ("Daily limit reached", "limit", "Partly off · Daily limit reached")] {
        let inbox = try snapshot("""
        [{"employee_id":"a","employee":"Alex","state":"blocked","reason":"\(reason)","health":"\(health)"}]
        """)
        let light = SidebarLights(inbox).light(for: person, at: .now)
        #expect(inbox.teamRows?.first?.status == words)
        #expect(light.words == words && light.label == words)
    }
}

@Test func adminFallback() throws {
    for team in ["null", "[{}]", #"[{"employee_id":"b","employee":"Alex","state":"waiting"},{"employee_id":"b","employee":"Alex","state":"working"}]"#] {
        let inbox = try snapshot(team)
        #expect(inbox.teamRows == nil)
        #expect(inbox.remainingNeeds == inbox.needs_you)
    }
}

@Test func adminTelemetry() throws {
    func label(_ unknown: Int, _ amount: Double) throws -> String {
        let inbox = try snapshot("""
        [{"employee_id":"a","employee":"Alex","state":"working",
          "today":{"runs":3,"unknown_cost_runs":\(unknown),"cost_usd":\(amount),"window_start":"2026-12-21T00:00:00Z"}}]
        """)
        return try #require(inbox.teamRows?.first).usage(in: eastern)
    }
    #expect(try label(0, 0) == "Since Sun, Dec 20, 7:00 PM · 3 runs · usage ≈ $0.00")
    #expect(try label(3, 0).hasSuffix("usage unknown"))
    #expect(try label(1, 2.25).hasSuffix("usage ≈ $2.25 · 1 unknown"))
    #expect(try label(4, 0) == "Runs and usage unavailable")
}

@Test func adminWake() throws {
    let inbox = try snapshot(#"""
    [{"employee_id":"a","employee":"Alex","state":"waiting","reason":"Next check 09:00 UTC","next_check":"2026-07-01T09:00:00Z"}]
    """#)
    #expect(inbox.teamRows?.first?.status(in: eastern) == "Waiting · Next check Jul 1, 5 AM")
}

@Test func adminFractionalWake() throws {
    let inbox = try snapshot(#"""
    [{"employee_id":"a","employee":"Alex","state":"waiting","next_check":"2099-01-01T09:01:02.123456Z"}]
    """#)
    #expect(inbox.teamRows?.first?.status(in: eastern) == "Waiting · Next check Jan 1, 4:01 AM")
}

@Test func adminFreshness() throws {
    func label(_ raw: String) throws -> String {
        let data = Data("""
        {"as_of":"\(raw)","needs_you":[],"worth_noticing":[],"blockers":[],"you_could":[]}
        """.utf8)
        let inbox = try JSONDecoder().decode(Inbox.self, from: data).validated()
        return inbox.freshness(in: eastern)
    }
    #expect(try label("2026-07-01T13:58:00.123456Z") == "Updated Jul 1, 9:58 AM")
    #expect(try label("bad") == "Update time unavailable")
    #expect(try snapshot("null").freshness(in: eastern) == "Update time unavailable")
}

@Test func adminQuestionRead() throws {
    let inbox = try snapshot(#"""
    [{"employee_id":"a","employee":"Alex","state":"waiting","questions_state":"refused"},
     {"employee_id":"b","employee":"Alex","state":"waiting","questions_state":"ok","needs_count":1},
     {"employee_id":"c","employee":"Cam","state":"waiting","questions_state":"ok","needs_count":0},
     {"employee_id":"d","employee":"Dev","state":"unknown","questions_state":"not_shared"},
     {"employee_id":"e","employee":"Eli","state":"unknown","questions_state":"error"},
     {"employee_id":"f","employee":"Fox","state":"unknown"},
     {"employee_id":"g","employee":"Gus","state":"unknown","questions_state":"ok","needs_count":2},
     {"employee_id":"h","employee":"Hal","state":"unknown","questions_state":"ok"},
     {"employee_id":"i","employee":"Ian","state":"unknown","questions_state":"future","needs_count":0}]
    """#)
    let rows = try #require(inbox.teamRows)
    #expect(rows.map { $0.needsLabel(readFailed: false) } == [
        "Couldn’t read Alex’s questions · Access refused", "Needs you: 1", "Needs you: 0",
        "Dev’s questions aren’t shared", "Couldn’t read Eli’s questions",
        "Question count unavailable", "Question count unavailable",
        "Question count unavailable", "Question count unavailable"])
    #expect(rows[2].needsLabel(readFailed: true) == "Couldn’t read Cam’s questions")
    #expect(rows[1].questions.map(\.title) == ["Ship?"])
    #expect(inbox.remainingNeeds.map(\.title) == ["When?"])
}

@Test func selectedShelfWarning() throws {
    func read(_ team: String, marker: String = #""questions_incomplete":true,"#) throws -> Inbox {
        let body = """
        {\(marker)"needs_you":[],"worth_noticing":[],"blockers":[],"you_could":[],"team":\(team)}
        """
        return try JSONDecoder().decode(Inbox.self, from: Data(body.utf8)).validated()
    }
    let inbox = try read(#"""
    [{"employee_id":"a","employee":"Alex","state":"waiting","questions_state":"refused"},
     {"employee_id":"b","employee":"Alex","state":"waiting","questions_state":"ok","needs_count":0},
     {"employee_id":"c","employee":"Cam","state":"waiting","questions_state":"error"},
     {"employee_id":"d","employee":"Dev","state":"waiting","questions_state":"not_shared"},
     {"employee_id":"e","employee":"Eli","state":"waiting","questions_state":"partial"}]
    """#)
    #expect(inbox.shelfWarning(for: "a") == "Couldn’t read Alex’s questions · Access refused")
    #expect(inbox.shelfWarning(for: "b") == nil)
    #expect(inbox.shelfWarning(for: "c") == "Couldn’t read Cam’s questions")
    #expect(inbox.shelfWarning(for: "d") == "Dev’s questions aren’t shared")
    #expect(inbox.shelfWarning(for: "e") == "Questions may be incomplete")
    #expect(inbox.shelfWarning(for: "missing") == "Questions may be incomplete")
    #expect(try read("null", marker: "").shelfWarning(for: "a") == nil)
    #expect(inbox.shelfNote(for: "a", name: "Alex") == "Can’t check whether Alex needs you right now")
    #expect(inbox.shelfNote(for: "b", name: "Alex") == nil)
    #expect(inbox.shelfNote(for: "d", name: "Dev") == "Dev’s requests don’t show here")
}
