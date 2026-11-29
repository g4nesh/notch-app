// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Turnbell",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Turnbell", targets: ["Turnbell"]),
        .executable(name: "turnbell-hook", targets: ["TurnbellHook"])
    ],
    targets: [
        .executableTarget(name: "Turnbell"),
        .executableTarget(name: "TurnbellHook", path: "Integrations/Bridge"),
        .testTarget(name: "TurnbellTests", dependencies: ["Turnbell"])
    ]
)
