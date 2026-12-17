// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "mac-eq",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "mac-eq", targets: ["CLI"]),
        .executable(name: "MacEQ", targets: ["App"]),
        .library(name: "DSPCore", targets: ["DSPCore"]),
    ],
    targets: [
        .target(name: "DSPCore", linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreAudio")]),
        .target(name: "MoondropMay", dependencies: ["DSPCore"]),
        .target(name: "Devices", dependencies: ["DSPCore", "MoondropMay"]),
        .executableTarget(name: "CLI", dependencies: ["DSPCore", "Devices"]),
        .target(name: "AppCore", dependencies: ["DSPCore"]),
        .executableTarget(name: "App", dependencies: ["DSPCore", "Devices", "AppCore"]),
        .testTarget(name: "DSPCoreTests", dependencies: ["DSPCore"], resources: [.copy("Resources")]),
        .testTarget(name: "AppCoreTests", dependencies: ["DSPCore", "AppCore"]),
        .testTarget(name: "MoondropMayTests", dependencies: ["DSPCore", "MoondropMay"], resources: [.copy("Resources")]),
    ]
)
