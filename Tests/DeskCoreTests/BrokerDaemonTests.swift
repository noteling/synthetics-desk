import Testing
@testable import DeskCore

@Test func fixedReadBootstrap() {
    for count in [0, 1, 2, 3] {
        for available in [false, true] {
            var calls = 0
            let ok = BrokerDaemon.bootstrap(argc: count) { path, service in
                calls += 1
                #expect(path == "/Library/Synthetics/Desk/broker.json")
                #expect(service == "com.synthetics.desk.read.v1")
                return available
            }
            #expect(calls == (count == 1 ? 1 : 0))
            #expect(ok == (count == 1 && available))
        }
    }
}
