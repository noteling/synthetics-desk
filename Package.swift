// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SyntheticsDesk",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "HistoryTransport"),
        .executableTarget(name: "DeskHistoryConsumer", dependencies: ["HistoryTransport"]),
        .target(name: "DeskCore", dependencies: ["HistoryTransport"], resources: [.copy("fixture-r1.json"), .copy("chat-v1.json"), .copy("blockers-v1.json"), .copy("tags.json")]),
        .executableTarget(name: "DeskReadBroker", dependencies: ["DeskCore"]),
        .executableTarget(name: "SyntheticsDesk", dependencies: ["DeskCore"]),
        .executableTarget(name: "ConsumerFixture", path: "Tests/ConsumerFixture"),
        .executableTarget(name: "PeerFixture", dependencies: ["DeskCore"], path: "Tests/PeerFixture"),
        .testTarget(name: "DeskCoreTests", dependencies: ["DeskCore", "DeskHistoryConsumer", "ConsumerFixture", "PeerFixture"]),
        .testTarget(name: "DeskViewTests", dependencies: ["DeskCore", "SyntheticsDesk"])
    ]
)
