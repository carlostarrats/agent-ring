// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "AgentRing",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "RingCore"),
        .executableTarget(name: "ring", dependencies: ["RingCore"]),
        .executableTarget(name: "AgentRing", dependencies: ["RingCore"]),
    ]
)
