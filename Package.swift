// swift-tools-version: 6.0
import PackageDescription

// No third-party dependencies on purpose: everything is built on frameworks that ship with macOS.
//
// Every feature area is a module made of two targets. `<Name>Core` holds its logic and never
// imports a UI framework. `<Name>` holds its views and its conformance to the contract in
// ModuleKit. The app target is the only place that knows them all, and the root helper links
// only the cores that have something to do as root. What a module takes from another one for its
// work in the app alone stands under `app`, so that it never ends up in the helper.
let modules: [(name: String, core: [Target.Dependency], app: [Target.Dependency], privileged: Bool)] = [
    ("Processes", ["Hardware"], [], true),
    ("Displays", ["Hardware"], [], false),
    ("Launcher", [], [], false),
    ("Tools", ["Hardware"], ["ProcessesCore"], true),
    ("Telemetry", ["Hardware", "ProcessesCore"], [], false),
    ("Boost", ["Hardware", "ProcessesCore", "TelemetryCore", "ToolsCore", "FansCore"], [], false),
    ("Fans", ["Hardware"], [], true),
    ("Battery", ["Hardware", "ProcessesCore", "ToolsCore"], [], true),
    ("Capture", [], [], false),
    ("Radar", ["TelemetryCore"], [], true),
    ("Lockdown", ["Hardware", "ToolsCore"], ["SoundCore"], true),
    ("Sound", ["Hardware", "DisplaysCore"], [], false),
    ("Windows", ["Hardware"], [], false),
    ("Storage", ["ProcessesCore"], [], false),
]

let package = Package(
    name: "Forcequitter",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ForcequitterKit"),
        // Everything that talks to hardware over interfaces macOS does not document, each behind
        // a protocol with a fallback.
        .target(name: "Hardware"),
        .target(name: "DesignKit"),
        .target(name: "ModuleKit", dependencies: ["ForcequitterKit", "Hardware"]),
        .executableTarget(name: "Forcequitter", dependencies: ["ForcequitterKit", "DesignKit", "ModuleKit"] + modules.map { .target(name: $0.name) }),
        .executableTarget(name: "ForcequitterHelper",
                          dependencies: ["ForcequitterKit"] + modules.filter(\.privileged).map { .target(name: $0.name + "Core") }),
        // The widget extension. macOS starts it through the entry point of app extensions, which is
        // why it is linked with one flag the package manager has no name for.
        .executableTarget(name: "ForcequitterWidgets", dependencies: ["TelemetryCore"],
                          swiftSettings: [.unsafeFlags(["-application-extension"])],
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])]),
        .target(name: "TestSupport", dependencies: ["ProcessesCore", "SoundCore", "DisplaysCore", "Hardware", "ForcequitterKit"], path: "Tests/TestSupport"),
        .testTarget(name: "ForcequitterKitTests", dependencies: ["ForcequitterKit", "TestSupport"]),
        .testTarget(name: "HardwareTests", dependencies: ["Hardware", "TestSupport"]),
        .testTarget(name: "ModuleKitTests", dependencies: ["ModuleKit"]),
        .testTarget(name: "ForcequitterTests", dependencies: ["Forcequitter", "TestSupport"]),
    ] + modules.flatMap { module -> [Target] in
        [
            .target(name: module.name + "Core", dependencies: ["ForcequitterKit"] + module.core),
            .target(name: module.name, dependencies: [.target(name: module.name + "Core"), "ForcequitterKit", "DesignKit", "ModuleKit"] + module.app),
            .testTarget(name: module.name + "CoreTests", dependencies: [.target(name: module.name + "Core"), "TestSupport"]),
            .testTarget(name: module.name + "Tests", dependencies: [.target(name: module.name), "TestSupport"]),
        ]
    }
)
