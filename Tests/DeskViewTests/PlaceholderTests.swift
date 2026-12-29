import DeskCore
import SwiftUI
import Testing
@testable import SyntheticsDesk

/// On the first screen the bar with Connect hung in the middle of the window (S1, picture 01): the text below it took only its own height.
@MainActor @Test func theFirstScreenFillsTheWindow() throws {
    let desk = DeskSession()
    let title = try #require(desk.placeholder)
    let host = NSHostingController(rootView: Placeholder(desk: desk, title: title))
    #expect(host.sizeThatFits(in: CGSize(width: 900, height: 600)) == CGSize(width: 900, height: 600))
}
