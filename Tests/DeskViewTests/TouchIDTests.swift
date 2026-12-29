import DeskCore
import LocalAuthentication
import Testing
@testable import SyntheticsDesk

/// Never asks: a test must not put a system prompt on someone's screen.
@Test func onlyASystemYesConfirms() {
    for code in [LAError.userCancel, .appCancel, .systemCancel, .authenticationFailed] {
        #expect(TouchID.outcome(LAError(code)) == .cancelled)
    }
    for code in [LAError.passcodeNotSet, .notInteractive, .invalidContext] {
        #expect(TouchID.outcome(LAError(code)) == .unavailable)
    }
    #expect(TouchID.outcome(CancellationError()) == .unavailable)
}
