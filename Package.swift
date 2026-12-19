// swift-tools-version: 6.0
import PackageDescription

// No third-party dependencies on purpose: everything is built on frameworks that ship with macOS.
let package = Package(
    name: "Forcequitter",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "ForcequitterCore"),
        .executableTarget(name: "Forcequitter", dependencies: ["ForcequitterCore"]),
        .executableTarget(name: "ForcequitterHelper", dependencies: ["ForcequitterCore"]),
        .target(name: "TestSupport", dependencies: ["ForcequitterCore"], path: "Tests/TestSupport"),
        .testTarget(name: "ForcequitterCoreTests", dependencies: ["ForcequitterCore", "TestSupport"]),
        .testTarget(name: "ForcequitterTests", dependencies: ["Forcequitter", "TestSupport"]),
    ]
)
