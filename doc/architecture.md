# Architecture

Forcequitter is a shell that hosts modules. A module is one feature area, such as force quitting or display control. Whatever is switched off does not exist at run time, and whatever is switched on only works while it is needed.

```mermaid
flowchart TD
    subgraph app["Forcequitter.app"]
        shell["Shell<br/>status item, panel, dock, palette"]
        kit["ModuleKit<br/>contract, registry, context, pulse"]
        module["Module<br/>views + conformance"]
        core["Module core<br/>logic, no interface code"]
        shell --> kit
        shell --> module
        module --> kit
        module --> core
    end
    subgraph helper["ForcequitterHelper (root, on demand)"]
        router["Router"]
        privileged["Module core<br/>privileged part"]
        router --> privileged
    end
    core -- "typed call over XPC" --> router
```

## Targets

| Target               | Holds                                                        | May import                         |
| -------------------- | ------------------------------------------------------------ | ---------------------------------- |
| `ForcequitterKit`    | Identity, wire format, JSON store                            | Foundation, Security, XPC          |
| `Hardware`           | Hardware and other desktops over undocumented interfaces, each behind a protocol        | IOKit, CoreGraphics |
| `<Name>Core`         | Logic of one module, and what the helper does for it         | ForcequitterKit, system frameworks without interface code |
| `DesignKit`          | Tokens, the mark, shared controls and rows; the walk of the keys from control to control; Reduce Motion, answered once for the whole panel | SwiftUI, AppKit |
| `ModuleKit`          | Module contract, registry, context, pulse, helper client     | ForcequitterKit, Hardware, SwiftUI |
| `<Name>`             | Views of one module and its conformance to the contract      | Its core, ModuleKit, DesignKit, other cores |
| `Forcequitter`       | The shell. The only target that knows every module           | Everything                         |
| `ForcequitterHelper` | The root helper: a router and the cores                      | ForcequitterKit, cores             |

A new module is two targets, one line in `Package.swift` and one line in `Roster.swift`. What it takes from another core only for its work in the app stands under `app` in that line, so that it never ends up in the root helper.

## Modules

| Module    | Core builds on          | Calls to the helper                         | Runs while the panel is closed                     |
| --------- | ----------------------- | ------------------------------------------- | -------------------------------------------------- |
| Processes | sysctl, libproc, kqueue | Terminate, restore and load launchd jobs, read usage | The block list watch, set off by process events    |
| Telemetry | `Hardware`, `ProcessesCore`, `nettop` | Read usage                    | A look every 4 s, only for readings in the menu bar |
| Displays  | `Hardware`              | None                                        | The key routing, set off by key presses; the other displays going along, set off by the built-in one |
| Windows   | Accessibility, `Hardware` | None                                        | A profile on its way, for three minutes at most; one that comes back with its desk, set off by displays |
| Sound     | Core Audio, Core Media I/O, `DisplaysCore` | None                     | The microphones kept muted, set off by whatever unmutes one |
| Battery   | `Hardware`, `ProcessesCore`, `ToolsCore` | Discharge to a level, stop, report; energy modes | A discharge, held by the helper |
| Fans      | `Hardware`              | Hold a plan, release, report                | A fan plan, held by the helper                     |
| Boost     | `ProcessesCore`, `TelemetryCore`, `FansCore`, `ToolsCore` | Energy modes, a fan plan | Slowing and freezing, set off by app switches; a fan plan, held by the helper |
| Capture   | ScreenCaptureKit, AVFoundation, Vision | None                         | A recording, a pinned capture                      |
| Radar     | `TelemetryCore`         | Read the neighbour table, raise the fence   | The fence, renewed every 30 s while devices are shut out |
| Lockdown  | `Hardware`, `ToolsCore`; `SoundCore` in the app | Block all traffic, lift it, Wi-Fi, report | A seal, in force until it is lifted and looked at every 30 s; what to say when you are back, set off by unlocking |
| Storage   | `getattrlistbulk`, `ProcessesCore` | None                             | Nothing by itself; a scan or a cleaning runs to its end |
| Tools     | `Hardware`; `ProcessesCore` in the app | Power switches for quiet sleep | Keep awake, with one timer or one process to wait for; the cover while presenting; clean mode; Bluetooth, set off by sleeping and waking |
| Launcher  | Spotlight's index       | None                                        | Nothing                                            |

## The Module Contract

| Member                  | Purpose                                                                    |
| ----------------------- | -------------------------------------------------------------------------- |
| `ModuleManifest`        | Everything known without creating the module: name, symbol, placement (dock or palette only), a probe of the machine, a factory |
| `start()`               | Wires up what reacts to events. Called once, right after creation          |
| `attention(_:)`         | The module came on screen or left it                                       |
| `stop()`                | Hands back to macOS whatever the module took over. What takes a moment, such as closing a movie or restoring the energy mode, goes through `host.finish`: quitting waits for it, up to 5 seconds |
| `headline`              | The line under the mark. News that nobody may be looking for goes through `host.announce`: into the header, or onto a card below the status item while the panel is closed |
| `scopes`, `scope`       | The pages of a module, shown as tabs along the bottom                      |
| `query`, `prompt`       | The composer's search                                                      |
| `actions`               | Buttons in the composer. Return runs the primary one, ⌘Return the secondary one. The text field says what a button does while the pointer is on it |
| `states`                | What the module is changing on the system right now: chips in the header, a dot in the rail and in the menu bar, entries behind a right-click. Each can be ended there, and _Everything back to macOS_ ends all of them. One marked `isLasting` is a setting that was made once and stays: it goes back with the rest, but gets no sign |
| `commands(matching:)`   | Entries for the command palette. A command can be the answer to the query itself, as a sum or `bri 40` |
| `example`               | Something the palette understands thanks to the module, shown while nothing is typed |
| `seek(_:)`              | The palette's text changed. Modules whose answers take time start looking here |
| `visit(_:)`             | Another module or a link leads here and names a place. The pages are found by what their tabs say, as in `forcequitter://show/telemetry/ports`; a module may know more places than that |
| `view()`                | The content between header and composer                                    |

## Zero Idle Cost

The rule is enforced by construction, then by tests, then by measurement.

| Layer        | What it guarantees                                                                                     |
| ------------ | ------------------------------------------------------------------------------------------------------ |
| Manifest     | A module that is off is a value. No object, no timer, no observer                                      |
| Context      | Clocks, delayed work and holds on event sources are handed out by `ModuleContext` and entered in a ledger. Switching a module off releases every entry |
| Pulse        | One timer serves every sampler. It runs only while the panel shows the module that asked for it, and not while the list of modules or the palette covers it |
| Lint test    | Module targets must not contain `Timer`, `asyncAfter`, `Task.sleep`, event taps or event monitors. Exceptions are listed with their reason |
| Module test  | Every shipped module is idle with the panel closed, and gone with an empty ledger once switched off     |
| Measurement  | `make footprint` reports memory, processor time, energy and wakeups of the installed app               |
| Displays off | The pulse rests while every display sleeps, from the moment the app starts                              |

The menu bar has a rule of its own. macOS draws a status item again for the menu bar of every display each time it changes, which costs about 45 ms whatever the picture is made of. So a module changes what it shows there only when it has something to say: readings follow at once what moves and after three looks what merely trembles, and a recording shows that it runs, not its seconds. For the same reason the name of an active state never holds a value that runs.

So has the main thread. At a beat of the pulse it takes in what was read, and draws. The reading itself, and every question that macOS takes a frame or two to answer, such as how root access stands, happens in the background.

## Hardware and Versions

Modules decide what they can do by probing the machine at hand, never from a list of models.

| Rule                         | Meaning                                                                                      |
| ---------------------------- | -------------------------------------------------------------------------------------------- |
| Probe, then promise          | `Availability` is `ready`, `limited` with a reason, or `unavailable` with a reason           |
| Tiers per device             | Each device gets the best backend that answers. Others fall back to the next tier            |
| Private interfaces stay thin | Anything undocumented sits behind a protocol, is looked up at run time and has a fallback    |
| Asked while you look         | A question of macOS comes up when a switch that needs the answer is flipped. Never at launch, and never behind a locked screen |
| Wishes survive               | A module the user switched on returns by itself once its hardware is there                   |

## The Helper

| Rule                    | Meaning                                                                                         |
| ----------------------- | ----------------------------------------------------------------------------------------------- |
| One helper              | Registered with `SMAppService`, started by launchd on demand, gone after 30 seconds of silence  |
| Typed calls only        | Each module declares its own call type. No shell, no generic file or key access                 |
| Routed by namespace     | The message carries the format version, the namespace and the call as JSON, at most 256 KB      |
| Validated by the helper | The helper derives what it acts on itself and refuses what fails its own checks                 |
| Pinned on both sides    | App and helper each require the other's team signature. Ad-hoc builds have no helper            |
| Version mismatch        | A helper of another version says so and exits, so launchd starts the one in the current bundle  |

## Files

Everything is kept under `~/Library/Application Support/Forcequitter`. Setting `FORCEQUITTER_HOME` to an absolute path moves it, which measurements and manual tests use to stay away from real settings. A file that cannot be read counts as nothing stored and is kept as `<name>.json.unreadable`, because whatever is saved next takes its place.

| File                                                                     | Holds                                                                                                         |
| ------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------- |
| `modules.json`                                                           | The modules switched on                                                                                       |
| `palette.json`                                                           | How often each command was run, for ranking                                                                   |
| `blocklist.json`                                                         | Blocked programs                                                                                              |
| `ended.json`                                                             | What was force quit and is not back yet, with the jobs that were unloaded with it                             |
| `displays.json`                                                          | Whether the Mac's keys are used, whether displays move together or go along with the built-in one, shades per display |
| `sound.json`                                                             | Whether the microphones are kept muted, and how loud each was before                                          |
| `shortcuts.json`                                                         | Keys the user gave a shortcut, or took from it                                                                |
| `telemetry.json`                                                         | The readings shown in the menu bar                                                                            |
| `windows.json`                                                           | Window profiles, one picture per desk setup, and which one goes into place by itself                          |
| `radar.json`, `radar-view.json`, `speed.json`                            | Names given to devices, which are shut out, what each was last known as, when and on which network, the view, past speed measurements |
| `capture.json`, `storage.json`                                           | Recording sound, the folder last saved to; how apps are sorted, what is never ticked, what the last cleaning freed, counting cloud folders |
| `boost.json`, `fans.json`, `battery.json`, `lockdown.json`, `tools.json` | What each of these modules was asked to do, and what it still has to put back                                 |
