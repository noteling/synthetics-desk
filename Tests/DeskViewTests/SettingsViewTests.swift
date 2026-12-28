import SwiftUI
import Testing
@testable import DeskCore
@testable import SyntheticsDesk

/// Every kind of value lays out, including a choice the file holds that the list doesn't.
@MainActor @Test func settingsDrawEveryKind() throws {
    let root = try JSONDecoder().decode(SettingNode.self, from: Data("""
    {"type":"object","fields":[
      {"name":"rows","node":{"type":"array","label":"Rows","help":"Help","items":[
        {"type":"object","fields":[{"name":"site","node":{"type":"string","value":"wiki"}},
          {"name":"access","node":{"type":"string","value":"admin","choices":["read","write"]}}]},
        {"type":"string","value":"plain"}],"row":{"type":"string","value":""}}},
      {"name":"on","node":{"type":"boolean","value":true}},
      {"name":"count","node":{"type":"number","value":"3"}},
      {"name":"fixed","node":{"type":"string","value":"x","read_only":true}},
      {"name":"unset","node":{"type":"string","value":"","state":"absent"}},
      {"name":"inner","node":{"type":"object","fields":[{"name":"empty","node":{"type":"array","items":[]}}]}}]}
    """.utf8))
    let host = NSHostingView(rootView: SettingEditor(node: .constant(root), label: nil).frame(width: 500).fixedSize())
    let height = host.fittingSize.height
    #expect(height > 300 && height < 900)
}
