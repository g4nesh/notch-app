// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Turnbell",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Turnbell", targets: ["Turnbell"]),
        .executable(name: "turnbell-hook", targets: ["TurnbellHook"]),
        .executable(name: "notch-chrome-host", targets: ["ChromeBridge"])
    ],
    targets: [
        .target(name: "NotchCore"),
        .target(name: "AudioListener"),
        .executableTarget(name: "Turnbell", dependencies: ["NotchCore", "AudioListener"]),
        .executableTarget(name: "TurnbellHook", dependencies: ["NotchCore"], path: "Integrations/Bridge"),
        .executableTarget(name: "ChromeBridge", dependencies: ["NotchCore"], path: "Integrations/ChromeBridge"),
        .testTarget(name: "TurnbellTests", dependencies: ["Turnbell"])
    ]
)
