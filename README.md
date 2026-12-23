<a id="readme-top"></a>

# [Forcequitter](https://github.com/jexnator/forcequitter) | Your Mac, Your Rules

<div align="center">
  <img src="doc/img/icon.png" alt="Forcequitter icon" width="128">
  <br />
  <a href="#getting-started">
    <img src="https://img.shields.io/badge/macOS-14_or_later-7B42BC?style=for-the-badge&logo=apple&logoColor=white" alt="macOS 14 or later" height="40">
  </a>

  <p align="center">
    A control centre in the menu bar: force quit and block anything, and a dozen more tools that cost nothing while they are off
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
    <li><a href="#modules">Modules</a></li>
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

Some apps live in the menu bar and offer no way to quit. Kill their process and macOS starts them again ten seconds later, because launchd was told to keep them alive. Forcequitter ends a program with all of its helpers, unloads the jobs that would restart it, and stops it on every later start if you block it.

Around that kill switch grew a set of tools a power user otherwise installs one by one: display control, window profiles, captures, a network radar, fan and battery control, a cleaner. Each is a module. A module that is off does not exist at run time, and one that is on works only while it is looked at or used.

<div align="center">
  <img src="doc/img/demo.gif" alt="Ticking an app, force quitting it, blocking two background agents" width="436">
</div>

<p align="right">(<a href="#readme-top">back to top</a>)</p>

## Which Scope Gets Handled?

Forcequitter only acts on what you ask for. It never ends, blocks, moves or removes anything on its own, apart from enforcing the block list you built.

### What Force Quitting Does

| **Task**                         | **Description**                                                                                                                                              |
| -------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| **Listing**                      | Shows every running program in its list: Apps, Background, System. Blocked and Ended hold what is kept out and what was quit. Helpers go with their app.      |
| **Finding the Culprit**          | Says first who does not respond or keeps a core busy. Every row carries its load and its memory, and the list sorts by either.                               |
| **Force Quit**                   | Sends `SIGKILL` to all processes of a program and to everything they started. Repeats until nothing is left, so watchdogs cannot revive each other.           |
| **Stopping the Restart**         | Unloads the launchd jobs of a third-party program, so `KeepAlive` does not bring it back. It stays gone until the next login or until you start it.           |
| **Starting Again**               | What was force quit waits under Ended. One press loads the jobs that went with it, services before its interface, and names any job that stays out.           |
| **Blocking**                     | Disables those launchd jobs for good and watches the system for the program. Every later start is ended within a fraction of a second.                        |
| **Root Access (optional)**       | Ends and blocks daemons that run as root through a small helper, after a one-time approval with Touch ID or password.                                         |
| **Unblocking**                   | Removes the rule and re-enables the launchd jobs it disabled.                                                                                                 |
| **Uninstalling**                 | Leads from a blocked app to Storage, which shows what it left in the Library and moves all of it to the Trash.                                                |

### What Stays With macOS

Forcequitter uses public interfaces and respects the limits macOS sets. Where a limit ends what a module can do, the module says so instead of working around it.

| **Limit**                        | **Description**                                                                                                                                              |
| -------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| **Shielded Processes**           | Security software with an Endpoint Security client can veto every signal to its own processes, also from root. Forcequitter names who vetoes, tags the program as protected and stops trying. It does not work around the veto. |
| **System Extensions**            | Network filters, VPN tunnels and drivers are started and supervised by macOS. They are tagged in the list and switched off under _Login Items & Extensions_ in System Settings. |
| **The Login Session**            | `launchd`, `kernel_task`, `WindowServer` and `loginwindow` are shown with a lock and never ended.                                                              |
| **Stop on Start, Not Before**    | A blocked program is ended right after it starts. Vetoing the start itself needs an entitlement that Apple grants to security vendors only.                    |
| **Other Desktops**               | macOS lets the windows of an app go to another desktop only all together. A window profile brings an app back if all of its windows belong on one desktop, and otherwise places each window on the desktop it is on. |
| **Cameras**                      | macOS has no switch for a camera and tells no app who uses one. Sound shows when one is on and leads to the list of apps that may use it.                     |
| **Microphones Without a Mute**   | Some have neither a mute nor a level macOS can set, the one of an iPhone among them. Sound mutes all the others and names the one that stays open.             |
| **The System's Charge Limit**    | Setting it needs an entitlement only Apple's own software has. Battery shows the limit macOS holds and can discharge to a level instead.                      |
| **Other Devices**                | Radar can shut a device out of this Mac. It cannot take it off the network.                                                                                   |
| **The Data of Other Apps**       | Without Full Disk Access macOS asks for the data of every single app. Storage waits for that one switch and looks at nothing before it is on.                 |
| **Apps of the Whole Mac**        | What came from the App Store or an installer package belongs to the administrator. Storage shows it in the Finder, which asks for the password, and clears away what it left after that. |

<div align="center">
  <img src="doc/img/apps-dark.png" alt="Apps with two of them ticked" width="285">
  <img src="doc/img/background-light.png" alt="Background programs in light appearance" width="285">
  <img src="doc/img/blocked-dark.png" alt="Block list" width="285">
</div>

<p align="right">(<a href="#readme-top">back to top</a>)</p>

## Modules

Switched on and off under _Modules and settings_. Processes and the Launcher are on after the first start.

| **Module**    | **What It Does**                                                                                                          | **Asks For**                                  |
| ------------- | ------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------- |
| **Processes** | Who hangs or keeps the Mac busy; force quit, stop the restart, start again with its services, block for good, uninstall    | Root access for daemons (optional)            |
| **Telemetry** | How the Mac is doing and which program is behind it; every open port, who holds it and how to free it; readings for the menu bar | Nothing                                |
| **Displays**  | Brightness, contrast and volume, one display at a time or all together, also with the light in the room; a dimmer for those without a channel; the Mac's keys for every display | Accessibility, for the keys |
| **Windows**   | Profiles that open your apps and put the windows of every desktop back, at a press or when the desk is connected again; halves and thirds by key or click | Accessibility |
| **Sound**     | Where sound goes and how loud, also on a display; who plays, who listens and through what; one mute for every microphone, for good if you like; whether a camera is on | Nothing |
| **Battery**   | How long it lasts, where the power goes and who works hardest; health and heat; uses the battery down to a level although plugged in | Root access, for the discharge and Low Power Mode |
| **Fans**      | Quiet, cool, full or a speed of your own for each fan, with a guard nothing switches off                                  | Root access                                   |
| **Boost**     | The app in front gets the fast cores; the others are slowed or frozen while they wait, and the page shows what that wins  | Root access, for fans and High Power Mode     |
| **Capture**   | Area, window or display, drawn on right where it was taken; text reading; pins; recordings; the latest ones to drag out   | Screen & System Audio Recording               |
| **Radar**     | Who is on the network, what each device is, how fast it answers; ping, a closer look, shutting one out; a speed test      | Local Network; root access for silent devices and the fence |
| **Lockdown**  | Lock the screen, mute every microphone, clear the clipboard and quit the apps you chose, in one move; sealing off also cuts every network and ejects every volume | Root access and Bluetooth, for sealing off |
| **Storage**   | One scan for everything that can go, and one click to clean it; a map of where the room went; apps removed with their leftovers | Full Disk Access                        |
| **Tools**     | Keep awake for a while, or until an app or a command is done; cover the desktop to present; clean mode for wiping keys and screen; eject all; quiet sleep | Accessibility for clean mode, root access for quiet sleep, Bluetooth to switch it off at night |
| **Launcher**  | Apps, files and sums in the command palette, found by beginnings and initials too                                         | Nothing                                       |

<div align="center">
  <img src="doc/img/telemetry-dark.png" alt="Readings of the machine" width="285">
  <img src="doc/img/displays-mixed-dark.png" alt="Three displays, each reached its own way" width="285">
  <img src="doc/img/windows-places-dark.png" alt="A map of the displays with every window, and where the one in front would go" width="285">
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

- `sysctl`, `libproc` and `kqueue` for the process table and new processes, without polling
- `launchctl` to unload, disable, restore and load launchd jobs
- DDC over the display's own channel, the SMC for sensors and fans, each behind a protocol with a fallback
- ScreenCaptureKit and AVFoundation for captures and recordings, Vision for text
- The accessibility interface to move windows, Core Audio and Core Media I/O for devices
- The neighbour table and Bonjour (`dnssd`) for who is on the network and what each device announces
- `pf` anchors for the network fence and for sealing off, hooked in and taken out without touching other rules
- `SMAppService` for launch at login and the privileged helper, XPC with code signing requirements between the two

**Footprint**

- 8.3 MB app bundle
- About 18 MB of memory after launch, about 35 MB once the panel has been opened
- No measurable processor use while the panel is closed: 1 ms and 4 wakeups per minute
- With every module on and four readings in the menu bar: 0.5 to 0.8 s of processor time per minute, and nothing while the displays sleep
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

3. **Open the panel** - Click the octagon in the menu bar. On the very first start the panel opens by itself, with the list of all modules to choose from.

4. **Keep it running** - Open _Modules and settings_ with the button at the top left of the panel and switch on _Launch at login_, so your blocks hold after a restart.

### Uninstalling

```bash
make uninstall
```

This lifts every block, re-enables the launchd jobs Forcequitter disabled, puts the sleep settings back, turns off root access and launch at login, then removes the app. Do not just drag the app to the Trash while programs are blocked: their launchd jobs would stay disabled.

<p align="right">(<a href="#readme-top">back to top</a>)</p>

## Usage

Click the octagon in the menu bar. The rail on the left holds the modules, the bar along the bottom the pages of the one that is open, and the capsule at the bottom searches, takes names and holds the actions.

| **Input**                  | **Action**                                                                   |
| -------------------------- | ---------------------------------------------------------------------------- |
| **⌘1 to ⌘9**               | Open a module                                                                |
| **⌃⇥**                     | Next page of the module. With Shift, the one before                          |
| **Type**                   | Search the module, or name what it asks a name for                           |
| **↑ ↓**                    | Move through the list. In Processes, with Shift, tick rows along the way     |
| **⇥**                      | To the next control, first to what a message offers, like _Undo_. ↩ presses it |
| **← → Space**              | With an empty text field: walk through the controls and press or adjust them |
| **↩** or the white button  | The main action: force quit, arrange, clean, look, record                    |
| **⌘↩**                     | The second action: block, look closer, show in the Finder                    |
| **Point at a round button** | The text field says what it does, and its keys                              |
| **⌘K**                     | Command palette: every command of every module, apps, files and sums         |
| **⌘,**                     | Modules and settings                                                         |
| **⌘/**                     | The list of shortcuts that work in every app                                 |
| **Esc**                    | One step back: the search, the ticks, the pick, then the panel               |
| **Right-click the icon**   | What is active right now, each ended with a click; settings, root access and _Quit Forcequitter_ |

Shortcuts that work in every app, each of which can be given other keys or none in the list of shortcuts:

| **Keys**                         | **Action**                                                        |
| -------------------------------- | ----------------------------------------------------------------- |
| **⇧⌘A**                          | Capture an area or a window                                       |
| **⌃⇧⌘A** and **⌥⇧⌘A**            | Capture the display at the pointer, copy text from the screen     |
| **⌃⌥⇧⌘A**                        | Start or stop a recording                                         |
| **⌃⌥ ← → ↑ ↓**                   | Window to a half. Left or right again: two thirds, then a third   |
| **⌃⌥ U I J K** and **D F G E T** | Window to a quarter, to a third, to two thirds                    |
| **⌃⌥↩** and **⌃⌥C**              | Window fills its display, window to the centre                    |
| **⌃⌥⌘ ← →**                      | Window to the previous or the next display                        |
| **⌃⌥⌫**                          | Window back where it was before it was sent to a place            |
| **⌃⌥⌘L**                         | Lockdown: lock, mute, clear and quit                              |
| **None until you set them**      | The palette, mute sound, mute the microphone, one per window profile, seal off, keep awake, present, clean mode, eject all, light or dark |

<p align="right">(<a href="#readme-top">back to top</a>)</p>

## System Architecture

A shell hosts the modules. Each module is two parts: a core with its logic, and its views. The app does everything it can with the rights of your user. Only what it is refused goes to the helper.

```mermaid
graph TB
    subgraph "Forcequitter.app, runs as you"
        A[Shell: menu bar item, panel, rail, palette] --> B[Registry: what is switched on]
        B --> C[Module: views and contract]
        C --> D[Module core: logic]
        B --> E[Context: the one clock, holds, shortcuts]
        C --> E
    end

    subgraph "ForcequitterHelper, runs as root on demand"
        F[Router] --> G[Cores of the modules that need root]
    end

    subgraph "macOS"
        H[Public frameworks]
        I[launchd, pf, pmset, SMC]
    end

    D -- "typed call over XPC, pinned by code signature" --> F
    D --> H
    G --> I
```

**Data Flow**: The registry creates a module when it is switched on and releases it when it is switched off. A module gets its clock from its context, and only while it is on screen; everything else it does is set off by an event or by you. What needs root travels to the helper as a typed call that the helper checks again by itself. Details in [How It Works](doc/how-it-works.md), the module contract and its zero idle cost rule in [Architecture](doc/architecture.md).

<p align="right">(<a href="#readme-top">back to top</a>)</p>

## Features

### Quit That Stays Quit

A program is ended as a whole: main process, helpers, child processes and the launchd jobs behind them. Blocked programs are stopped on every start, and each rule counts how often that happened. The icon is the switch: it springs back when pressed, stays lit while the panel is open and flashes when a blocked program was stopped. A violet dot says that something is active, such as a boost or a recording; what it is stands under the pointer.

<div align="center">
  <img src="doc/img/menubar.png" alt="Menu bar icon: idle, with something active, lit" width="300">
</div>

### The Machine at a Glance

Load per core, memory and its pressure, graphics, the hottest core, fans and network, calmed for the eye. Any reading can go into the menu bar, where it follows at once what moves and leaves alone what merely trembles.

Battery, Fans and Boost act on what the readings show. Battery says until when it lasts and what drinks it. Every fan has a slider, and the diagram above shows what that means at which heat. Boost clears the fast cores for the app in front and gives everything back when it ends.

<div align="center">
  <img src="doc/img/strip-dark.png" alt="Readings in the menu bar next to the icon" width="560">
</div>
<div align="center">
  <img src="doc/img/battery-dark.png" alt="Battery: how long it lasts and where the power goes" width="285">
  <img src="doc/img/fans-light.png" alt="Fans: a slider for each, and what it means at which heat" width="285">
  <img src="doc/img/boost-on-dark.png" alt="Boost: who has the fast cores, before and now" width="285">
</div>

### Windows Back in Place

A profile keeps which apps are open, where every window is, to the point, and on which desktop, once per desk setup: the same _Work_ looks different on the wide display at home and on the two in the office. Arranging opens what is closed, sends every window to its place and brings apps back to their desktop, without a swipe. _Undo_ puts everything back where it was before. A profile can also go into place by itself whenever its desk is connected again; it then moves only what is open. A single window goes to a half, a quarter or a third by key or click, and the map shows where before it moves.

<div align="center">
  <img src="doc/img/windows-dark.png" alt="A window profile with a picture of every desktop, and what can be done with it" width="285">
  <img src="doc/img/sound-light.png" alt="Sound: where it goes, who plays, and the other devices" width="285">
</div>

### Captures and Recordings

Every display freezes, you drag a frame or click a window, and its tools stand under it at once. Copy it as it is, save it under a name and in a folder of your choice (the folder is offered again the next time); either way the capture draws back into the lower right corner and says what became of it, with a button to save what was only copied, put the frame right, or take up a tool and draw on the capture where it was taken: arrows, steps, boxes, text, a highlighter, hiding. Drawing starts in a colour that shows on that capture, light or dark. Text in a frame is read and copied. A recording is of one display, of every display with a file each, or of a frame. What a shortcut did while the panel is closed is said on a small card below the status item.

The latest ones stand below as pictures, wherever they were saved. A click unfolds what can be done with one, from copying its text to pinning it on screen, and each can be dragged into another app as the file it is.

<div align="center">
  <img src="doc/img/capture-dark.png" alt="What a capture can be of" width="285">
  <img src="doc/img/capture-video-dark.png" alt="What a recording can be of" width="285">
</div>
<div align="center">
  <img src="doc/img/editor-dark.png" alt="A capture with an arrow, steps, a note, a highlight and something hidden" width="580">
</div>

### The Network Around You

Radar shows the devices on your network by how fast they answer, says what each most likely is, which ones are new and which were here before and are away. macOS shows an app only who answers; with root access Radar finds the silent ones too. It listens to what they announce over Bonjour: the name their owner gave them, their model, and what they offer. A shared folder, a shared screen or a remote login opens from the list. A device can be asked, looked at closer, named, and shut out of this Mac, and the list copied as a table. The speed test measures both ways and the delay while the line is busy, and says what the line is good for and what holds it back.

<div align="center">
  <img src="doc/img/radar-picked-dark.png" alt="Devices on the network, one of them picked" width="285">
  <img src="doc/img/radar-speed-dark.png" alt="A speed measurement" width="285">
</div>

### Leaving the Desk, or Staying at It

Lockdown is one press from any app: the screen locks, every microphone and speaker that can be muted falls silent, the clipboard is cleared and the apps you chose quit. Sealing off goes further. Every network is cut, volumes are ejected, and it stays that way, also if Forcequitter is quit, until you lift it with Touch ID or your password. What could not be done is said, not glossed over.

Tools are for the opposite. The Mac stays awake for half an hour, until 17:30, or until the command in your terminal is done; the kernel says when, nobody keeps looking. Presenting puts a calm surface over the desktop of every display. Clean mode turns the screen black, so that every smudge shows, and takes every key while you wipe. A volume that does not want to go names the app that holds it.

<div align="center">
  <img src="doc/img/lockdown-light.png" alt="Lockdown and what it does" width="285">
  <img src="doc/img/tools-active-dark.png" alt="Tools: kept awake until a build is done, while presenting" width="285">
</div>

### Room on the Disk

One scan finds what can go within seconds, on seven shelves with exact sizes. What comes back by itself is ticked: caches of closed apps, old logs, build data, package downloads. The rest is yours to decide: apps nobody opened for half a year, leftovers of apps that are gone, installers, large and old files, duplicates. Every find opens down to the single file, and nothing goes before you press Clean. What cannot be made again moves to the Trash, from where one press puts it back.

Space shows where the room went, as tiles and as a list, with a way into every folder. Apps go together with what they left in the Library. Storage looks at nothing before Full Disk Access is on, so macOS never asks folder by folder; folders of cloud services stay out unless you ask for them, and no look downloads anything. There is no virus scanner and no button that pretends to free memory.

<div align="center">
  <img src="doc/img/storage-dark.png" alt="What a scan found, sorted by who decides" width="285">
  <img src="doc/img/storage-space-light.png" alt="Where the disk space went" width="285">
  <img src="doc/img/storage-apps-dark.png" alt="An app and what it left behind" width="285">
</div>

### Keyboard First, Small and Native

Open, type a few letters, press Return. The palette runs every command of every module, finds apps and files, does sums, and takes `quit mail` or `block mail` at its word. No dependencies, no background polling, no telemetry of its own, no network access apart from what Radar does on your word. The interface exists only while the panel is open.

<p align="right">(<a href="#readme-top">back to top</a>)</p>

## Folder Structure

```bash
forcequitter
├── LICENSE
├── Makefile
├── Package.swift
├── README.md
├── Resources
├── Sources
│   ├── DesignKit
│   ├── Forcequitter
│   ├── ForcequitterHelper
│   ├── ForcequitterKit
│   ├── ForcequitterWidgets
│   ├── Hardware
│   ├── ModuleKit
│   ├── <Module>
│   └── <Module>Core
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

| **Target**              | **Role**                                                                                        |
| ----------------------- | ----------------------------------------------------------------------------------------------- |
| **ForcequitterKit**     | What app and helper share: identity, wire format, JSON store, the packet filter's anchors.      |
| **Hardware**            | What goes over undocumented interfaces, to hardware or other desktops, each with a fallback.        |
| **ModuleKit**           | The module contract, the registry, the context that hands out clocks, the list of shortcuts.    |
| **DesignKit**           | Tokens, the mark and shared controls.                                                           |
| **`<Module>Core`**      | The logic of one module, and what the helper does for it. No interface code.                    |
| **`<Module>`**          | The views of one module and its conformance to the contract.                                    |
| **Forcequitter**        | The shell: status item, panel, rail, command palette. The only target that knows every module.  |
| **ForcequitterHelper**  | The root helper. A router in front of the cores of the modules that need root.                  |
| **ForcequitterWidgets** | Readings of the machine as a widget.                                                            |

<p align="right">(<a href="#readme-top">back to top</a>)</p>

## Root Access

Some things macOS refuses a user: signalling a daemon, setting a fan, loading a rule into the packet filter. Root access is optional and off by default. Without it, every module does what it can and says what it cannot.

| **Step**              | **Description**                                                                                                  |
| --------------------- | ---------------------------------------------------------------------------------------------------------------- |
| **Signed Build**      | The helper only works in a build signed with an Apple-issued certificate. An ad hoc build has no root access.     |
| **One-Time Approval** | Click the lock in the panel and allow Forcequitter under _Login Items & Extensions_ in System Settings.           |
| **On Demand**         | macOS starts the helper when it is needed. It exits 30 seconds after its last request.                            |
| **Typed Calls**       | Seven modules have calls of their own. No shell, no generic file or key access, and nothing held once the app is gone. |

Requirements, steps, every call and the trust model are in the [Root Access Guide](doc/root-access.md).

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
make footprint    # Measures memory, processor time, energy and wakeups of the installed app
```

The installed app also says what it finds on the Mac it runs on. Each check reads only, unless its line says otherwise:

```bash
open -n -a Forcequitter --args --check-access ~/Desktop/check.txt   # Which permissions macOS grants
```

| **Check**                                       | **Says**                                                                      |
| ----------------------------------------------- | ----------------------------------------------------------------------------- |
| `--check-access`, `--check-helper`              | The permissions macOS grants, and whether the helper answers                  |
| `--check-displays`, `--check-sound`             | Every display and how it is reached; sound devices and cameras                |
| `--check-fans`, `--check-radar`, `--check-speed` | Fans and sensors; the devices on the network; a real speed measurement       |
| `--check-battery`                               | Charge, flow and health next to `pmset`; sets the energy modes to what they are |
| `--check-boost`                                 | Slows and freezes a program of its own and measures it; what a change of apps costs |
| `--check-fence`                                 | Shuts one device out for a moment and lifts the fence again; with an address, that one |
| `--check-lockdown`, `--check-tools`             | What a lockdown would find to lock, silence and eject; what the tools have to work with |
| `--check-windows`, `--check-windows-move`       | Windows within reach on every desktop; sends two of them aside and back       |
| `--check-windows-desktops`                      | Brings a small window of its own to another desktop and back                  |
| `--check-record`, `--check-storage`             | Records three seconds and reads the movie back; what a scan finds, timed      |
| `--check-processes`                             | Who uses the processor and the memory over three seconds, to hold against `top` |
| `--check-telemetry`                             | The readings next to what `top`, `vm_stat` and `lsof` say about the same seconds |
| `--check-restart`                               | What was force quit and waits to be started again; with a name, starts it     |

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
