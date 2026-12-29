import Foundation

/// What Connect needs from the command that setup installed. The code is good for one use within seconds:
/// it goes straight to the service and is never shown, saved or logged.
struct ConnectCode: Equatable, Sendable {
    let code: String
    let port: UInt16
}

enum ConnectFailure: Error, Equatable {
    case setup, command

    var description: String {
        switch self {
        case .setup: "Desk isn’t set up on this Mac, or its setup has changed. Choose Set Up."
        case .command: "Desk couldn’t connect. Choose Set Up to check it and start its service again."
        }
    }
}

/// Runs the owner's own `synthetics desk connect` and reads one code from its pipe.
///
/// `connect.json`, written by setup, says where that command is. It decides which program Desk starts, so it
/// counts only while nobody but this account can write it. The arguments are fixed here.
public struct Connector: Sendable {
    let folder: URL
    var limit: TimeInterval = 15
    var environment = ProcessInfo.processInfo.environment
    static let most = 4096

    public init(app: String) {
        self.init(folder: URL.applicationSupportDirectory.appending(path: app))
    }

    init(folder: URL) { self.folder = folder }

    struct Setup: Decodable, Equatable {
        let v: Int
        let python, package, root: String
        let port: UInt16
    }

    func setup() throws -> Setup {
        guard OwnFile.isFolder(folder.path),
              let data = OwnFile.read(folder.appending(path: "connect.json").path, most: Self.most),
              let setup = try? JSONDecoder().decode(Setup.self, from: data),
              setup.v == 1, setup.port > 0,
              [setup.python, setup.package, setup.root].allSatisfy({ $0.hasPrefix("/") && !$0.contains("\0") })
        else { throw ConnectFailure.setup }
        return setup
    }

    func fetch() async throws -> ConnectCode {
        let setup = try setup()
        let command = OwnCommand(python: setup.python, package: setup.package, environment: environment)
        switch await command.run(["connect", "--root", setup.root], limit: limit, most: Self.most) {
        case .notStarted: throw ConnectFailure.setup
        case .exit(0, let output):
            guard let code = Self.parse(output), code.port == setup.port else { throw ConnectFailure.command }
            return code
        case .exit, .lost: throw ConnectFailure.command
        }
    }

    static func parse(_ data: Data) -> ConnectCode? {
        struct Line: Decodable { let v: Int; let port: UInt16; let code: String }
        guard let keys = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?.keys,
              Set(keys) == ["v", "port", "code"],
              let line = try? JSONDecoder().decode(Line.self, from: data), line.v == 1, line.port > 0,
              line.code.wholeMatch(of: /[a-z0-9]{5}(-[a-z0-9]{5}){3}/) != nil else { return nil }
        return ConnectCode(code: line.code, port: line.port)
    }
}
