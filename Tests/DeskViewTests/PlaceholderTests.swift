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

/// macOS 14 gives an empty page's title one line: the first screen said "Connect Desk to your emplo…".
/// Later versions wrap it by themselves, so only the title is measured here, with that limit around it.
@MainActor @Test func aLongPageTitleIsNeverCutOff() throws {
    func height(_ title: some View) -> CGFloat {
        NSHostingView(rootView: title.font(.largeTitle.bold()).lineLimit(1).frame(width: 360)).fittingSize.height
    }
    let title = try #require(DeskSession().placeholder)
    let cut = height(Label(title, systemImage: "lock"))
    #expect(height(PageTitle("Desk", systemImage: "lock")) == cut)
    #expect(height(PageTitle(title, systemImage: "lock")) > cut * 1.5)
}
