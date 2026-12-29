import SwiftUI
import Testing
@testable import SyntheticsDesk

/// On the first screen the buttons filled 40% of the window's height (S1, picture 01). They keep one line's height, at the right edge.
@MainActor @Test(arguments: [false, true]) func connectButtonsStayOnOneLine(busy: Bool) {
    let host = NSHostingController(rootView: ConnectButtons(busy: busy, trySample: {}, connect: {}))
    let size = host.sizeThatFits(in: CGSize(width: 900, height: 600))
    #expect(size.height > 10 && size.height < 60)
    #expect(size.width == 900)
}
