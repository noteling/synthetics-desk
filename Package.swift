// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SyntheticsDesk",
    platforms: [.macOS(.v14), .iOS(.v17)],
    targets: [
        .target(name: "DeskCore", resources: [.copy("fixture-r1.json"), .copy("chat-v1.json"), .copy("blockers-v1.json"), .copy("tags.json")]),
        .executableTarget(name: "SyntheticsDesk", dependencies: ["DeskCore"]),
        .testTarget(name: "DeskCoreTests", dependencies: ["DeskCore"]),
        .testTarget(name: "DeskViewTests", dependencies: ["DeskCore", "SyntheticsDesk"])
    ]
)
