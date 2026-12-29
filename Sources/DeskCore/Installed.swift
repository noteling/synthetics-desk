import Foundation

/// One Synthetics on this Mac that employees run on: which Python, which package folder, which employees' folder.
public struct Installed: Hashable, Identifiable, Sendable {
    public let python, package, root: String
    /// Folder names of the employees that start with it.
    public var homes: [String] = []
    public var id: String { [python, package, root].joined(separator: "\n") }
}

/// Finds them through the employees' own launch agents, so nobody has to name a folder or a program.
/// A launch agent says which program Desk starts next, so each one counts only if nobody else can write it.
struct InstalledFinder: Sendable {
    var agents = URL.libraryDirectory.appending(path: "LaunchAgents")
    static let most = 65536
    private static let marker = Data("<!-- Managed by Synthetics launch-agent helper v1. -->".utf8)

    private struct Agent: Decodable {
        let Label: String
        let ProgramArguments: [String]
        let EnvironmentVariables: [String: String]
    }

    /// The one with the most employees first.
    func find() -> [Installed] {
        guard OwnFile.isFolder(agents.path),
              let names = try? FileManager.default.contentsOfDirectory(atPath: agents.path) else { return [] }
        var found = [String: Installed]()
        for name in names.sorted() where name.hasPrefix("com.synthetics.worker.") && name.hasSuffix(".plist") {
            guard let one = read(name) else { continue }
            found[one.id, default: Installed(python: one.python, package: one.package, root: one.root)].homes += one.homes
        }
        return found.values.sorted { ($1.homes.count, $0.id) < ($0.homes.count, $1.id) }
    }

    private func read(_ name: String) -> Installed? {
        guard let data = OwnFile.read(agents.appending(path: name).path, most: Self.most),
              data.range(of: Self.marker) != nil,
              let agent = try? PropertyListDecoder().decode(Agent.self, from: data),
              agent.Label + ".plist" == name,
              agent.ProgramArguments.count >= 6,
              Array(agent.ProgramArguments[1...4]) == ["-u", "-m", "synthetics", "--home"],
              let package = agent.EnvironmentVariables["PYTHONPATH"] else { return nil }
        let python = agent.ProgramArguments[0], home = agent.ProgramArguments[5]
        // With a colon, PYTHONPATH would be a list of folders.
        guard [python, package, home].allSatisfy({ $0.hasPrefix("/") && !$0.contains("\0") }), !package.contains(":"),
              // An employee that was deleted can leave its launch agent behind.
              let real = realpath(home, nil) else { return nil }
        defer { free(real) }
        let folder = URL(fileURLWithPath: String(cString: real))
        return Installed(python: python, package: package, root: folder.deletingLastPathComponent().path,
                         homes: [folder.lastPathComponent])
    }
}
