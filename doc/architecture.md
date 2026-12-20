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
| `Hardware`           | Everything that reaches hardware over undocumented interfaces, each behind a protocol | IOKit, CoreGraphics |
| `<Name>Core`         | Logic of one module, and what the helper does for it         | ForcequitterKit, system frameworks without interface code |
| `DesignKit`          | Tokens, the mark, shared controls and rows                   | SwiftUI, AppKit                    |
| `ModuleKit`          | Module contract, registry, context, pulse, helper client     | ForcequitterKit, SwiftUI           |
| `<Name>`             | Views of one module and its conformance to the contract      | Its core, ModuleKit, DesignKit     |
| `Forcequitter`       | The shell. The only target that knows every module           | Everything                         |
| `ForcequitterHelper` | The root helper: a router and the cores                      | ForcequitterKit, cores             |

A new module is two targets, one line in `Package.swift` and one line in `Roster.swift`.

## The Module Contract

| Member                  | Purpose                                                                    |
| ----------------------- | -------------------------------------------------------------------------- |
| `ModuleManifest`        | Everything known without creating the module: name, symbol, placement (dock or palette only), a probe of the machine, a factory |
| `start()`               | Wires up what reacts to events. Called once, right after creation          |
| `attention(_:)`         | The module came on screen or left it                                       |
| `stop()`                | Hands back to macOS whatever the module took over                          |
| `headline`              | The line under the mark                                                    |
| `scopes`, `scope`       | Sub-areas, shown as chips                                                  |
| `query`, `prompt`       | The composer's search                                                      |
| `actions`               | Buttons in the composer. Return runs the primary one, ⌘Return the secondary one |
| `states`                | What the module is changing on the system right now, shown as chips        |
| `commands(matching:)`   | Entries for the command palette. A command can be the answer to the query itself, as a sum or `bri 40` |
| `seek(_:)`              | The palette's text changed. Modules whose answers take time start looking here |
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
| Measurement  | `make footprint` reports memory, processor time and wakeups of the installed app                       |

## Hardware and Versions

Modules decide what they can do by probing the machine at hand, never from a list of models.

| Rule                         | Meaning                                                                                      |
| ---------------------------- | -------------------------------------------------------------------------------------------- |
| Probe, then promise          | `Availability` is `ready`, `limited` with a reason, or `unavailable` with a reason           |
| Tiers per device             | Each device gets the best backend that answers. Others fall back to the next tier            |
| Private interfaces stay thin | Anything undocumented sits behind a protocol, is looked up at run time and has a fallback    |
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

Everything is kept under `~/Library/Application Support/Forcequitter`. Setting `FORCEQUITTER_HOME` to an absolute path moves it, which measurements and manual tests use to stay away from real settings.

| File             | Holds                                              |
| ---------------- | -------------------------------------------------- |
| `modules.json`   | The modules switched on                            |
| `palette.json`   | How often each command was run, for ranking        |
| `blocklist.json` | Blocked programs                                   |
| `displays.json`  | Whether the Mac's keys are used, and shades per display |
