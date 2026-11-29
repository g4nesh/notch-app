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
        .target(name: "NotchCore"),
        .executableTarget(name: "Turnbell", dependencies: ["NotchCore"]),
        .executableTarget(name: "TurnbellHook", dependencies: ["NotchCore"], path: "Integrations/Bridge"),
        .testTarget(name: "TurnbellTests", dependencies: ["Turnbell"])
    ]
)
