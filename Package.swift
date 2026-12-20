// swift-tools-version: 6.0
import PackageDescription

// No third-party dependencies on purpose: everything is built on frameworks that ship with macOS.
let package = Package(
    name: "Forcequitter",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ForcequitterKit"),
        .target(name: "DesignKit"),
        .target(name: "ProcessesCore", dependencies: ["ForcequitterKit"]),
        .target(name: "ModuleKit", dependencies: ["ForcequitterKit"]),
        .executableTarget(name: "Forcequitter", dependencies: ["ForcequitterKit", "DesignKit", "ModuleKit", "ProcessesCore"]),
        .executableTarget(name: "ForcequitterHelper", dependencies: ["ForcequitterKit", "ProcessesCore"]),
        .target(name: "TestSupport", dependencies: ["ProcessesCore"], path: "Tests/TestSupport"),
        .testTarget(name: "ForcequitterKitTests", dependencies: ["ForcequitterKit"]),
        .testTarget(name: "ModuleKitTests", dependencies: ["ModuleKit"]),
        .testTarget(name: "ProcessesCoreTests", dependencies: ["ProcessesCore", "TestSupport"]),
        .testTarget(name: "ForcequitterTests", dependencies: ["Forcequitter", "TestSupport"]),
    ]
)
