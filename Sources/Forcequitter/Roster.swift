import Battery
import Boost
import Capture
import Displays
import Fans
import Launcher
import Lockdown
import ModuleKit
import Processes
import Radar
import Sound
import Storage
import Telemetry
import Tools
import Windows

/// Every module the app ships, in the order of the dock. This is the only place that knows them
/// all: a new feature area is two targets and one line here.
enum Roster {
    static let modules: [ModuleManifest] = [
        ProcessesModule.manifest,
        TelemetryModule.manifest,
        DisplaysModule.manifest,
        WindowsModule.manifest,
        SoundModule.manifest,
        BatteryModule.manifest,
        FansModule.manifest,
        BoostModule.manifest,
        CaptureModule.manifest,
        RadarModule.manifest,
        LockdownModule.manifest,
        StorageModule.manifest,
        ToolsModule.manifest,
        LauncherModule.manifest,
    ]

    /// What is switched on before the user has chosen anything.
    static let defaults: [ModuleID] = [ProcessesModule.manifest.id, LauncherModule.manifest.id]
}
