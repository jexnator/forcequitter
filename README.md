<a id="readme-top"></a>

# [Forcequitter](https://github.com/jexnator/forcequitter) | Your Mac, Your Rules

<div align="center">
  <img src="doc/img/icon.png" alt="Forcequitter icon" width="128">
  <br />
  <a href="#getting-started">
    <img src="https://img.shields.io/badge/macOS-14_or_later-7B42BC?style=for-the-badge&logo=apple&logoColor=white" alt="macOS 14 or later" height="40">
  </a>

  <p align="center">
    A menu bar app that force quits anything on your Mac and keeps blocked software from coming back
    <br />
    <a href="#getting-started"><strong>Install it »</strong></a>
    <br />
    <br />
    <a href="doc/how-it-works.md">How It Works</a>
    ·
    <a href="doc/architecture.md">Architecture</a>
    ·
    <a href="https://github.com/jexnator/forcequitter/issues">Report Bug</a>
    ·
    <a href="https://github.com/jexnator/forcequitter/issues">Request Feature</a>
  </p>
</div>

<details>
  <summary><strong>ToC</strong></summary>
  <ol>
    <li><a href="#about-the-project">About The Project</a></li>
    <li><a href="#which-scope-gets-handled">Which Scope Gets Handled?</a></li>
    <li><a href="#built-with">Built With</a></li>
    <li><a href="#getting-started">Getting Started</a></li>
    <li><a href="#usage">Usage</a></li>
    <li><a href="#system-architecture">System Architecture</a></li>
    <li><a href="#features">Features</a></li>
    <li><a href="#folder-structure">Folder Structure</a></li>
    <li><a href="#root-access">Root Access</a></li>
    <li><a href="#contributing">Contributing</a></li>
    <li><a href="#license">License</a></li>
    <li><a href="#acknowledgments">Acknowledgments</a></li>
  </ol>
</details>

## About The Project

Some apps live in the menu bar and offer no way to quit. Kill their process and macOS starts them again ten seconds later, because launchd was told to keep them alive. Apple's Force Quit window does not even list them.

Forcequitter sits in the menu bar and lists everything that runs: apps, menu bar agents, background processes and macOS itself. It ends a program together with all of its helper processes and unloads the launchd jobs that would restart it. Block a program and it is stopped every time it tries to start, until you unblock it.

<div align="center">
  <img src="doc/img/demo.gif" alt="Ticking an app, force quitting it, blocking two background agents" width="436">
</div>

<p align="right">(<a href="#readme-top">back to top</a>)</p>

## Which Scope Gets Handled?

Forcequitter only acts on what you tick. It never ends or blocks anything on its own, apart from enforcing the block list you built.

### What Forcequitter Does

| **Task**                         | **Description**                                                                                                                                              |
| -------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| **Listing**                      | Shows every running program in four lists: Apps, Background, System, Blocked. Helper processes are grouped under the app they belong to.                      |
| **Force Quit**                   | Sends `SIGKILL` to all processes of a program and to everything they started. Repeats until nothing is left, so watchdogs cannot revive each other.           |
| **Stopping the Restart**         | Unloads the launchd jobs of a third-party program, so `KeepAlive` does not bring it back. It stays gone until the next login or until you start it.           |
| **Blocking**                     | Disables those launchd jobs for good and watches the system for the program. Every later start is ended within a fraction of a second.                        |
| **Root Access (optional)**       | Ends and blocks daemons that run as root through a small helper, after a one-time approval with Touch ID or password.                                         |
| **Unblocking**                   | Removes the rule and re-enables the launchd jobs it disabled.                                                                                                 |

### What Stays With macOS

| **Limit**                        | **Description**                                                                                                                                              |
| -------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| **Shielded Processes**           | Security software with an Endpoint Security client can veto every signal to its own processes, also from root. Forcequitter names who vetoes, tags the program as protected and stops trying. It does not work around the veto. |
| **System Extensions**            | Network filters, VPN tunnels and drivers are started and supervised by macOS. They are tagged in the list and switched off under _Login Items & Extensions_ in System Settings. |
| **The Login Session**            | `launchd`, `kernel_task`, `WindowServer` and `loginwindow` are shown with a lock and never ended.                                                              |
| **macOS Itself**                 | System software can be force quit, and macOS restarts what it needs. It cannot be blocked.                                                                    |
| **Stop on Start, Not Before**    | A blocked program is ended right after it starts. Vetoing the start itself needs an entitlement that Apple grants to security vendors only.                    |
| **Blocks Need Forcequitter**     | The watch runs inside the app. Turn on _Launch at Login_ so blocks hold after a restart. Disabled launchd jobs stay disabled either way.                       |

<div align="center">
  <img src="doc/img/apps-dark.png" alt="Apps with two of them ticked" width="285">
  <img src="doc/img/background-light.png" alt="Background programs in light appearance" width="285">
  <img src="doc/img/blocked-dark.png" alt="Block list" width="285">
</div>

<p align="right">(<a href="#readme-top">back to top</a>)</p>

## Built With

[![Swift][Swift-badge]][Swift-url]
[![SwiftUI][SwiftUI-badge]][SwiftUI-url]
[![AppKit][AppKit-badge]][AppKit-url]

<details>
  <summary><strong>Technical Details</strong></summary>

**Language & Build**

- Swift 6 with strict concurrency checking
- Swift Package Manager and a Makefile, no Xcode project
- No third-party dependencies: only frameworks that ship with macOS

**Interface**

- AppKit for the status item and the borderless panel
- SwiftUI for everything inside the panel, limited to APIs available since macOS 14
- System fonts and SF Symbols only, light and dark appearance

**System Layer**

- `sysctl` and `libproc` to read the process table without privileges
- `kqueue` process notes to notice new processes without polling
- `launchctl` to unload, disable and restore launchd jobs
- `SMAppService` for launch at login and the privileged helper
- XPC with code signing requirements between app and helper

**Footprint**

- 2.2 MB app bundle
- About 18 MB of memory after launch, about 32 MB once the panel has been opened
- No measurable processor use while the panel is closed: 1 ms and 4 wakeups per minute
- Measured, not estimated: see [Footprint](doc/footprint.md)

</details>

<p align="right">(<a href="#readme-top">back to top</a>)</p>

## Getting Started

Forcequitter is built from source. One command builds, signs and installs it.

### Prerequisites

- **macOS 14 Sonoma or later**. Developed and tested on macOS 27 on Apple silicon.
- **Xcode 16 or later**, for the Swift 6 toolchain. Built and tested with Xcode 27:

  ```bash
  swift --version  # Should be 6.0 or higher
  ```

- **Optional: a code signing certificate**, only needed for [root access](#root-access).

### Installation

1. **Clone the repository**

   ```bash
   git clone https://github.com/jexnator/forcequitter.git
   cd forcequitter
   ```

2. **Build and install**

   ```bash
   make install
   ```

   This builds a release, signs it with the first code signing identity in your keychain, copies `Forcequitter.app` to `/Applications` and starts it. For a universal app run `make install ARCHS="arm64 x86_64"`.

3. **Open the panel** - Click the octagon in the menu bar. On the very first start the panel opens by itself.

4. **Keep it running** - Open _Modules and settings_ with the button at the top left of the panel and switch on _Launch at login_, so your blocks hold after a restart.

### Uninstalling

```bash
make uninstall
```

This lifts every block, re-enables the launchd jobs Forcequitter disabled, turns off root access and launch at login, then removes the app. Do not just drag the app to the Trash while programs are blocked: their launchd jobs would stay disabled.

<p align="right">(<a href="#readme-top">back to top</a>)</p>

## Usage

Tick what should go, then press one of the two buttons in the capsule at the bottom.

| **Input**                  | **Action**                                                         |
| -------------------------- | ------------------------------------------------------------------ |
| **Click a row**            | Tick or untick it                                                  |
| **Shift-click a row**      | Tick everything between the last click and this row                |
| **⌘A**                     | Tick everything on screen: the current list or all search results  |
| **Type**                   | Search by name or path across all lists                            |
| **↑ ↓**                    | Move the highlight. With Shift, tick rows along the way            |
| **↩** or the white button  | Force quit what is ticked, or the highlighted row                  |
| **⌘↩** or the ⊘ button     | Block it for good                                                  |
| **+**                      | Block a program that is not running, picked from disk              |
| **⌃⇥**                     | Next list. With Shift, the one before                              |
| **⌘K**                     | Command palette: find a program or a command by typing            |
| **⌘,**                     | Modules and settings                                               |
| **Esc**                    | Clear the search, then the ticks, then close the panel             |
| **Right-click the icon**   | Menu with settings, root access and _Quit Forcequitter_            |

<p align="right">(<a href="#readme-top">back to top</a>)</p>

## System Architecture

A shell hosts modules, and force quitting is the first of them. The app does everything it can with the rights of your user. Only what it is refused goes to the helper.

```mermaid
graph TB
    subgraph "Forcequitter.app, runs as you"
        A[Shell: menu bar item, panel, palette] --> B[Processes module]
        B --> C[Terminator]
        B --> D[Sentinel]
        B --> E[Blocklist]
    end

    subgraph "ForcequitterHelper, runs as root on demand"
        F[Router] --> G[Terminator]
    end

    subgraph "macOS"
        H[Process table]
        I[launchd]
    end

    B -- "XPC, pinned by code signature" --> F
    C --> H
    C --> I
    D -- "kqueue: fork, exec, exit" --> H
    G --> H
    G --> I
```

**Data Flow**: The module reads the process table and groups it into programs. A verdict goes to the Terminator, which unloads launchd jobs and sends `SIGKILL`; processes of other users are handed to the helper with the same request. The Sentinel watches for blocked programs and feeds every match back into the Terminator. Details in [How It Works](doc/how-it-works.md), the module contract and its zero idle cost rule in [Architecture](doc/architecture.md).

<p align="right">(<a href="#readme-top">back to top</a>)</p>

## Features

### Everything in One List

Apps with a Dock icon, menu bar agents, processes without any interface and macOS itself, each in its own list. A search spans all of them and matches names and paths, so one word finds every part of a product.

### Quit That Stays Quit

A program is ended as a whole: main process, helpers, child processes and the launchd jobs behind them. Software that ignores polite signals or restarts itself does not get a second chance.

### Block List

Blocked programs are stopped on every start. Each rule counts how often that happened. Unblocking puts everything back the way it was.

### A Kill Switch in the Menu Bar

The icon is the switch: it springs back when pressed, stays lit while the panel is open and flashes when a blocked program was stopped. On a Force Touch trackpad every kill is felt.

<div align="center">
  <img src="doc/img/menubar.png" alt="Menu bar icon, idle and lit" width="240">
</div>

### Keyboard First

Open, type a few letters, press Return. Range selection with Shift and select all with ⌘A work as in Finder.

### Small and Native

No dependencies, no background polling, no telemetry, no network access. The interface exists only while the panel is open.

<p align="right">(<a href="#readme-top">back to top</a>)</p>

## Folder Structure

```bash
forcequitter
├── LICENSE
├── Makefile
├── Package.swift
├── README.md
├── Resources
│   ├── AppIcon.icns
│   ├── Info.plist
│   └── ch.jexnator.forcequitter.helper.plist
├── Sources
│   ├── DesignKit
│   ├── Forcequitter
│   ├── ForcequitterHelper
│   ├── ForcequitterKit
│   ├── ModuleKit
│   ├── Processes
│   └── ProcessesCore
├── Tests
├── doc
│   ├── architecture.md
│   ├── footprint.md
│   ├── how-it-works.md
│   ├── img
│   └── root-access.md
└── tools
    └── footprint.swift
```

| **Target**             | **Role**                                                                                         |
| ---------------------- | ------------------------------------------------------------------------------------------------ |
| **ForcequitterKit**    | What app and helper share: identity, wire format, JSON store.                                     |
| **ModuleKit**          | The module contract, the registry and the context that hands out clocks.                          |
| **DesignKit**          | Tokens, the mark and shared controls.                                                             |
| **ProcessesCore**      | Process table, grouping, termination, launchd, block list, sentinel. No interface code.           |
| **Processes**          | The first module: lists, selection and the block list.                                            |
| **Forcequitter**       | The shell: status item, panel, dock, command palette.                                             |
| **ForcequitterHelper** | The root helper. A router in front of the module cores.                                           |

<p align="right">(<a href="#readme-top">back to top</a>)</p>

## Root Access

Programs tagged `root` in the list belong to another user, and macOS refuses to let you signal them. Root access is optional and off by default.

| **Step**             | **Description**                                                                                                  |
| -------------------- | ---------------------------------------------------------------------------------------------------------------- |
| **Signed Build**     | The helper only works in a build signed with an Apple-issued certificate. An ad hoc build has no root access.      |
| **One-Time Approval** | Click the lock in the panel and allow Forcequitter under _Login Items & Extensions_ in System Settings.           |
| **On Demand**        | macOS starts the helper when it is needed. It exits 30 seconds after its last request.                             |

Requirements, steps and the trust model are in the [Root Access Guide](doc/root-access.md).

<p align="right">(<a href="#readme-top">back to top</a>)</p>

## Contributing

Contributions are welcome. The codebase is small on purpose and should stay that way.

**Development Workflow**:
Fork the repository, create a feature branch with a descriptive name (`feature/vendor-grouping`), follow the existing structure and comment style, make sure the tests pass, then open a pull request that explains the change and its motivation.

**Checks**:

```bash
make test         # Unit and integration tests, they start and end throwaway processes
make test-system  # Adds tests that load a throwaway job into your launchd session
make assets       # Regenerates the icon and the README pictures from the real views
make footprint    # Measures memory, processor time and wakeups of the installed app
```

<p align="right">(<a href="#readme-top">back to top</a>)</p>

## License

Distributed under the MIT License. See `LICENSE` file for complete terms and conditions.

<p align="right">(<a href="#readme-top">back to top</a>)</p>

## Acknowledgments

- **[Claude for iOS](https://claude.ai/download)** for the interface this panel is modelled on: layout, controls and neutral colours
- **[Shields.io](https://shields.io/)** for the badges

<p align="right">(<a href="#readme-top">back to top</a>)</p>

<!-- MARKDOWN LINKS & IMAGES -->

[Swift-badge]: https://img.shields.io/badge/Swift_6-F05138?style=for-the-badge&logo=swift&logoColor=white
[Swift-url]: https://www.swift.org/
[SwiftUI-badge]: https://img.shields.io/badge/SwiftUI-0A84FF?style=for-the-badge&logo=swift&logoColor=white
[SwiftUI-url]: https://developer.apple.com/swiftui/
[AppKit-badge]: https://img.shields.io/badge/AppKit-1D1D1F?style=for-the-badge&logo=apple&logoColor=white
[AppKit-url]: https://developer.apple.com/documentation/appkit
