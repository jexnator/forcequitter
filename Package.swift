// swift-tools-version: 6.0
import PackageDescription

// No third-party dependencies on purpose: everything is built on frameworks that ship with macOS.
//
// Every feature area is a module made of two targets. `<Name>Core` holds its logic and never
// imports a UI framework, so the privileged helper can link it. `<Name>` holds its views and its
// conformance to the contract in ModuleKit. The app target is the only place that knows them all.
let modules = ["Processes"]

let package = Package(
    name: "Forcequitter",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ForcequitterKit"),
        .target(name: "DesignKit"),
        .target(name: "ModuleKit", dependencies: ["ForcequitterKit"]),
        .executableTarget(name: "Forcequitter", dependencies: ["ForcequitterKit", "DesignKit", "ModuleKit"] + modules.map { .target(name: $0) }),
        .executableTarget(name: "ForcequitterHelper", dependencies: ["ForcequitterKit"] + modules.map { .target(name: $0 + "Core") }),
        .target(name: "TestSupport", dependencies: ["ProcessesCore"], path: "Tests/TestSupport"),
        .testTarget(name: "ForcequitterKitTests", dependencies: ["ForcequitterKit"]),
        .testTarget(name: "ModuleKitTests", dependencies: ["ModuleKit"]),
        .testTarget(name: "ForcequitterTests", dependencies: ["Forcequitter", "TestSupport"]),
    ] + modules.flatMap { name -> [Target] in
        [
            .target(name: name + "Core", dependencies: ["ForcequitterKit"]),
            .target(name: name, dependencies: [.target(name: name + "Core"), "ForcequitterKit", "DesignKit", "ModuleKit"]),
            .testTarget(name: name + "CoreTests", dependencies: [.target(name: name + "Core"), "TestSupport"]),
            .testTarget(name: name + "Tests", dependencies: [.target(name: name), "TestSupport"]),
        ]
    }
)
