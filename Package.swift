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
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
    ],
    targets: [
        .target(name: "DSPCore", linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreAudio")]),
        .target(name: "MoondropMay", dependencies: ["DSPCore"]),
        .target(name: "Devices", dependencies: ["DSPCore", "MoondropMay"]),
        .executableTarget(name: "CLI", dependencies: ["DSPCore", "Devices"]),
        .target(name: "AppCore", dependencies: ["DSPCore"]),
        .executableTarget(name: "App", dependencies: ["DSPCore", "Devices", "AppCore", .product(name: "Sparkle", package: "Sparkle")]),
        .testTarget(name: "DSPCoreTests", dependencies: ["DSPCore"], resources: [.copy("Resources")]),
        .testTarget(name: "AppCoreTests", dependencies: ["DSPCore", "AppCore"]),
        .testTarget(name: "MoondropMayTests", dependencies: ["DSPCore", "MoondropMay"], resources: [.copy("Resources")]),
    ]
)
