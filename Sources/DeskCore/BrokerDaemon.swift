import Darwin
import Dispatch
import XPC

package enum BrokerDaemon {
    static func bootstrap(argc: Int, start: (String, String) -> Bool) -> Bool {
        guard argc == 1 else { return false }
        return start("/Library/Synthetics/Desk/broker.json", "com.synthetics.desk.read.v1")
    }

    package static func run() -> Never {
        _ = bootstrap(argc: CommandLine.arguments.count) { path, name in
            guard let listener = BrokerPolicy.load(path)?.listener() else { return false }
            let port = xpc_connection_create_mach_service(
                name, nil, UInt64(XPC_CONNECTION_MACH_SERVICE_LISTENER))
            listener.start(port)
            // Retain the listening endpoint until process exit.
            _ = Unmanaged.passRetained(port)
            dispatchMain()
        }
        exit(EXIT_FAILURE)
    }
}
