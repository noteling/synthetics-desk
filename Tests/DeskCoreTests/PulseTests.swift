import Foundation
import Testing
@testable import DeskCore

@Test func ownerTypingCadence() {
    var pulse = TypingPulse()
    let start = ContinuousClock.now
    #expect(pulse.edit(at: start) == true)
    #expect(!pulse.edit(at: start + .milliseconds(1999)) == true)
    #expect(pulse.edit(at: start + .seconds(2)) == true)
    #expect(!pulse.edit(at: start + .seconds(3)) == true)
    #expect(!pulse.stopIfIdle(at: start + .milliseconds(5999)) == true)
    #expect(pulse.stopIfIdle(at: start + .seconds(6)) == true)
    #expect(!pulse.stop() == true)
    #expect(pulse.edit(at: start + .seconds(7)) == true)
    #expect(pulse.stop() == true)
    #expect(pulse.edit(at: start + .seconds(8)) == true)
}
