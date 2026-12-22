# How Forcequitter Works

Forcequitter ends a program the way macOS runs it: as a set of processes that launchd may keep restarting. This page describes what happens when you quit or block something. The code lives in `Sources/ProcessesCore`.

- [What Counts as a Program](#what-counts-as-a-program)
- [The Three Verdicts](#the-three-verdicts)
- [Termination Sequence](#termination-sequence)
- [When a Program Resists](#when-a-program-resists)
- [The Sentinel](#the-sentinel)
- [Load, Memory and Who Hangs](#load-memory-and-who-hangs)
- [The Other Modules](#the-other-modules)
- [Files on Disk](#files-on-disk)

## What Counts as a Program

Processes are grouped by where their executable lives. The group is what you tick in the panel.

| **Executable path**                                        | **Program**                                                    |
| ---------------------------------------------------------- | -------------------------------------------------------------- |
| Inside an `.app`, `.appex`, `.xpc`, `.systemextension`, `.dext` | The outermost such bundle, with every helper nested in it      |
| Anywhere else                                              | The executable itself                                          |

| **Tab**        | **Contains**                                                                                           |
| -------------- | ------------------------------------------------------------------------------------------------------ |
| **Apps**       | Programs with a Dock icon, the same set as Apple's Force Quit window                                   |
| **Background** | Third-party programs without one. _Menu bar & agents_ have a user interface, _Processes_ have none      |
| **System**     | Everything under `/System`, `/usr` (except `/usr/local`), `/bin`, `/sbin` and `/Library/Apple`          |
| **Blocked**    | Your block list                                                                                        |
| **Ended**      | What was force quit and can be started again                                                           |

## The Three Verdicts

| **Verdict** | **Used for**                     | **Signal**  | **launchd jobs of the program** | **Comes back**                          |
| ----------- | -------------------------------- | ----------- | ------------------------------- | --------------------------------------- |
| **Kill**    | Anything in a system location    | `SIGKILL`   | Untouched                       | When macOS needs it                     |
| **Quit**    | Third-party programs, _Force Quit_ | `SIGKILL` | Unloaded (`launchctl bootout`)  | At the next login, or when you start it |
| **Block**   | Third-party programs, _Block_    | `SIGKILL`   | Disabled, then unloaded         | Not until you unblock it                |

`SIGKILL` cannot be caught or ignored. Unloading the launchd job is what stops `KeepAlive` from starting the program again ten seconds later.

## Starting Again

A program that was quit waits under _Ended_ with the jobs that were unloaded with it. _Start again_ loads them and opens the app.

| **Rule**               | **Meaning**                                                                                                                    |
| ---------------------- | ------------------------------------------------------------------------------------------------------------------------------ |
| Noted at the quit      | Label, domain, the job's file and its SHA-256, taken down while launchd still has the job                                      |
| Services first         | Jobs of the whole Mac, then services of the session, then what brings up the interface, then the app itself                    |
| Only what was unloaded | The helper loads system jobs from its own notes in `/var/run`, never from a path the app sends                                 |
| Only the same file     | In a folder launchd reads jobs from or in the program's bundle, a plain file only its owner writes, root's in `/Library`       |
| Unchanged              | A file whose content or label differs from what was noted is not loaded                                                        |
| Named when it fails    | Every job that stays out is said by its label, with the reason                                                                 |
| Until it is back       | An entry goes once the program runs with all its jobs loaded, or with the next start of the Mac                                |

## Termination Sequence

```mermaid
sequenceDiagram
    participant U as You
    participant A as Forcequitter.app
    participant L as launchd
    participant K as Kernel
    participant H as Helper (root)

    U->>A: Tick a program, press Force Quit or Block
    loop up to 6 rounds, until nothing is left
        A->>K: Read the process table
        A->>A: Collect the program's processes and all their descendants
        A->>L: launchctl list: which of them are launchd jobs?
        A->>L: disable (Block only), then bootout
        A->>K: SIGKILL every process
    end
    alt some processes belong to another user
        A->>H: Same request over XPC
        H->>L: disable / bootout in the system domain
        H->>K: SIGKILL
        H-->>A: Outcome
    end
    A-->>U: "Gone", "stays out" or "resists"
```

Several rounds are needed because watchdog processes restart each other: whatever appears after one round dies in the next. The helper receives a path and a verdict, never process IDs, and works out the processes itself.

## When a Program Resists

If something is still running after the last round, Forcequitter works out why and says so instead of trying again.

| **Finding**          | **How it is told**                                                                                   | **What ends the program**                                  |
| -------------------- | ---------------------------------------------------------------------------------------------------- | ---------------------------------------------------------- |
| **Runs as root**     | The signal is refused by a process of another user, and the sender is not root                         | [Root access](root-access.md)                              |
| **Protected**        | The signal is refused although Unix permissions allow it: by your own process, or when root sends it   | The product's own uninstaller or its management console    |
| **System extension** | The executable lives in a `.systemextension` or `.dext` bundle                                         | _Login Items & Extensions_ in System Settings              |
| **Restarted**        | It died and is back, started by something outside the program                                          | Block it, or end what restarts it                          |
| **Helper silent**    | Root was needed and the helper did not answer                                                          | Turn root access off and on again                          |

A refusal that Unix permissions do not explain comes from an Endpoint Security client: a root process with Apple's entitlement `com.apple.developer.endpoint-security.client` may veto signals. Security products protect their own processes this way. Forcequitter looks for such a client signed by the same team as the program and shows the name on its certificate.

A protected program is tried once. Its row carries a `protected` tag, and the sentinel leaves it alone until Forcequitter restarts or root access changes. Blocking it still disables its launchd job, which takes effect at the next login unless the product re-enables it. Forcequitter does not attempt to get around the veto.

## The Sentinel

While the block list is not empty, the sentinel keeps one kernel note (`kqueue`, `EVFILT_PROC`) per running process and is woken on every fork, exec and exit.

| **Event** | **Reaction**                                                                                   |
| --------- | ---------------------------------------------------------------------------------------------- |
| **Fork**  | Find the new processes, attach a note to each, compare their path with the block list            |
| **Exec**  | Compare the new path: this catches a process that turns into a blocked program after it started  |
| **Exit**  | Forget the process                                                                             |

A match runs the _Block_ verdict again, so a launchd job that only now showed up gets disabled on its first attempt. There is no polling. With an empty block list the sentinel does not run at all.

A blocked bundle that starts from a different path (moved, or translocated by Gatekeeper) is recognised by its bundle identifier through the launch notifications of `NSWorkspace`.

## Load, Memory and Who Hangs

Read every two seconds while the list is on screen, and never otherwise. The figures of a program cover all of its processes.

| **Reading**        | **Comes from**                                                                                                         | **Without root access**                     |
| ------------------ | ---------------------------------------------------------------------------------------------------------------------- | ------------------------------------------- |
| **Load**           | Processor time spent between two looks, 100 % being one core. The kernel's own accounting for your processes, `ps` for all others | Complete                          |
| **Memory**         | The footprint the kernel keeps, the figure `top` shows                                                                  | Your own programs. The rest stays empty, because `ps` only knows another measure |
| **Not responding** | One question to every app in the Dock, whether it is in front, with 0.4 seconds to answer. Two silences in a row count   | Complete, needs Accessibility               |
| **Frozen**         | The state of the process: something stopped it, such as Boost                                                           | Complete                                    |

The question whether an app is in front costs it nothing. Asking for more would switch on the accessibility support of browsers, which slows them down.

What macOS starts to work for an app, such as the process that draws its web pages, is counted as part of that app. The kernel notes for whom a process works. Ending or blocking a program still goes by its own files only.

## Readings and Who Is Behind Them

Telemetry says how the Mac is doing, and names the programs that take most of it. Both are read every two seconds while the overview is on screen. A reading in the menu bar alone takes one look every four seconds, without names.

| **Reading**     | **The Mac as a whole**                                    | **Who takes it**                                                       |
| --------------- | --------------------------------------------------------- | ---------------------------------------------------------------------- |
| **Processor**   | The kernel's ticks per core                               | Processor time per process, as in Processes                            |
| **Memory**      | App memory, wired and compressed, as in Activity Monitor  | The footprint per process                                              |
| **Graphics**    | The driver's own share of busy time                       | The driver's account per client, in the I/O registry                   |
| **Network**     | Counters of Ethernet, Wi-Fi and cellular                  | Bytes per connection, by one look of `nettop`                          |
| **Ports**       |                                                           | Listening sockets of every user, by one look of `nettop`               |
| **Heat, fans**  | Sensors of the SMC                                        |                                                                        |

`nettop` may see the sockets of every user, needs no root access and takes about 20 milliseconds. `netstat` hands an empty list to any program that does not ship with macOS.

Before a listener is ended, the kernel is asked once more whether that process still holds that port. A service that macOS starts again is reported as back. For a service that belongs to macOS, such as the AirPlay receiver, the row leads to its switch in System Settings instead.

## Who Gets the Fast Cores

Apple Silicon has fast and slow cores, and macOS decides who runs where. Boost tells it that everything except the app in front can wait.

| **What happens to an app**  | **By**                                                | **Measured on a program that only computes, M1 Pro** |
| --------------------------- | ----------------------------------------------------- | ---------------------------------------------------- |
| Slowed                      | The background priority of macOS: slow cores, last in line for disk and network | 1.00 fast core before, 0.00 after; it keeps running at less than a third of the pace |
| Frozen                      | `SIGSTOP`, and `SIGCONT` to wake it                   | No processor time at all                             |
| In front or set free        | Nothing                                               | Unchanged                                            |

An app is held back as a whole: what it started, what lies in its bundle, and what macOS runs for it, such as the processes that draw web pages. A program that starts while its parent is slowed is born slowed and stays that way after only the parent is let go. So whatever joined an app during the boost is let go with it.

| **Left alone**                               | **For how long**                                                            |
| -------------------------------------------- | --------------------------------------------------------------------------- |
| Finder and the apps in the menu bar          | Until you choose otherwise                                                  |
| An app that plays or records sound           | As long as it does, whatever was chosen                                     |
| A tool that every key press passes through   | Always. Held back, it would slow down or take away the keyboard             |

What is held is written to disk before it happens. If the app crashes, a guard process wakes what was frozen, and the next launch lets go of the rest.

## Fans and Their Guard

The helper sets the fans, looks at the hottest sensor every two seconds and evens the heat out, quicker upwards than downwards. A plan is one share for all fans, one for each, or a line over the heat; a share is a part of what that very fan can do. Whatever plan it holds, these rules stand above it:

| **When**                               | **Then**                                                               |
| -------------------------------------- | ---------------------------------------------------------------------- |
| 85 °C and more                         | A floor under the plan rises with the heat                             |
| 95 °C and more                         | Full speed, at once                                                    |
| No sensor can be read                  | macOS gets the fans back                                               |
| A fan does not turn as it is told      | macOS gets the fans back, and the app says which fan                   |
| The app quits or crashes, the helper ends | macOS gets the fans back                                            |

Fans and Boost can ask at the same time. For each fan the one that wants more air wins, and when it lets go, the other one's plan is still there.

## The Other Modules

Each module stands on what macOS offers for its job. Where that is not a documented interface, it sits behind a protocol in `Sources/Hardware`, is looked up at run time and has a fallback.

| **Module**            | **Stands on**                                                                                                                                                                     |
| --------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Telemetry**         | Counters of the kernel for load, memory and traffic, the SMC for temperatures and fans, `nettop` for connections and ports                                              |
| **Displays**          | DDC over the display's own channel for external displays, the system's brightness for the built-in one, a dimmer of its own for the rest. macOS says when it moves the built-in one, so nothing is polled to follow it |
| **Windows**           | The accessibility interface for position and size of windows, on every desktop; a display is told apart by maker, model and serial number; the window server for [desktops](#between-desktops) |
| **Sound**             | Core Audio for devices, volume and mute, and for which program plays or listens through which of them; Core Media I/O for cameras; both say when something changes. The volume of a display goes over the display's own channel. Nothing is ever listened to |
| **Battery**           | The battery's own account in the I/O registry for charge, flow and wear; a key of the SMC, written by the helper, to set the adapter aside; `pmset` for Low Power Mode              |
| **Fans**              | Keys of the SMC, read as the user and written by the helper within the limits [the hardware reports](#fans-and-their-guard)                                                        |
| **Boost**             | [Priorities and signals](#who-gets-the-fast-cores), the kernel's account of the time a process spent on the fast cores, `pmset` for High Power Mode                                |
| **Capture**           | ScreenCaptureKit for pictures and recordings, AVFoundation for the movie (H.264 in an MP4), Vision for text                                                                       |
| **Radar**             | Echo requests over an unprivileged socket, Bonjour for what devices announce, the [neighbour table](#who-is-on-the-network) of the kernel, `networkQuality` for the speed test, a `pf` anchor for the fence |
| **Lockdown**          | A `pf` anchor that blocks all traffic, hooked in next to whatever rules are there, and reported as up only while the packet filter really runs with it; Core Audio for every device that can be silenced, and not only the ones in use |
| **Tools**             | A power assertion to stay awake, listed by `pmset -g assertions` under the app's name; the kernel's word for the end of a process; a window between the desktop and the apps while presenting; an event tap for clean mode; `pmset` for quiet sleep |
| **Storage**           | A walk that takes whole folders from the kernel at once, on several cores: no link followed, no volume left, a file with several names counted once, nothing fetched from a cloud; then [rules for what can go](#what-can-go) |
| **Launcher**          | The folders apps live in, and the index Spotlight keeps anyway                                                                                                                    |

## Between Desktops

No documented interface knows the desktops one swipes between. The window server has functions that do: those that move a single window answer nobody but the Dock on macOS 27, the one that ties a whole app to a desktop answers everybody. Forcequitter ties an app for the moment of the move and loosens the tie at once, so that new windows open where you are. A desktop is remembered by the name macOS keeps for it, whatever order the desktops are in.

| **Case**                                                                                   | **What a profile does**                                                        |
| ------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------ |
| All windows of an app belong on one desktop                                                | Brings the app there, without a swipe and without a change of what is in front |
| An app's windows belong on several desktops, or one the profile does not know is elsewhere | Places each window on the desktop it is on, and says so                        |
| You tied the app to a desktop in the Dock, or one of its windows is full screen            | Leaves the app on its desktop, and says so                                     |
| The profile was saved on another desk, or before it kept desktops                          | Places windows, and leaves desktops alone                                      |
| An update of macOS takes the function away                                                 | Places each window on the desktop it is on                                     |

`--check-windows-desktops` shows whether an app still follows, with a small window of its own.

A window is found again by its title, then by how the title begins, then by the shortest way to a place that is left. One that is where it belongs stays there, even if a browser shows another page by now.

## A Desk That Comes Back

A profile can go into place by itself whenever its displays are connected again. macOS says when a display comes or goes: nothing is polled, and nothing listens unless a profile has this switched on.

| **Case**                                                         | **What happens**                                                                              |
| ---------------------------------------------------------------- | --------------------------------------------------------------------------------------------- |
| The displays are back, in the size and place they were saved in  | Three seconds after the last change every open window goes to its place; closed apps stay closed |
| A display blinks or wakes up, or the Dock moves                  | Nothing, the desk was never gone                                                              |
| The screen is locked, or the displays are off                    | It waits until somebody is back; macOS hands out no window before that                        |
| You were faster and arranged by hand                             | Nothing                                                                                       |

## Who Is on the Network

No single source knows every device. Radar asks all of them at once and puts together what they say:

| **Source**                 | **Knows**                                                        | **Misses**                                    |
| -------------------------- | ---------------------------------------------------------------- | --------------------------------------------- |
| A ping to every address    | Who answers, and how fast                                        | Phones and firewalls that keep silent         |
| Bonjour and SSDP           | Names, models and services                                       | Whoever announces nothing                     |
| Neighbour table, as an app | The router: macOS 27 leaves the rest out                         | Everyone else, and every hardware address     |
| Neighbour table, as root   | Whoever is awake: the ping makes each one say its hardware address | Whom the router keeps apart, as on a guest network |

The helper reads the table only once you allowed Local Network. Without it Radar says "At least" and offers the lock. A hardware address is what a device is recognised by, so names, _New_ and _Away_ take root access as well. What is new or away counts for each network on its own.

## What Can Go

A scan looks at everything once and sorts what it finds by who can decide. Only what is made again by itself is ticked.

| **Find**                     | **Counts if**                                                                                   | **Goes**                          |
| ---------------------------- | ----------------------------------------------------------------------------------------------- | --------------------------------- |
| App caches                   | The app is closed. Of an open one they are shown, and can go once it quits                      | At once                           |
| Caches with more in them     | They may hold what is not made again, such as music for offline use. Never ticked               | To the Trash                      |
| Logs, device software        | Nothing was written to a log for two weeks                                                      | At once                           |
| Xcode builds, package downloads | They lie where the tool keeps them                                                           | At once                           |
| Idle projects                | Nobody touched the repository for two months: its dependencies and build data, never its source | To the Trash                      |
| Unused apps                  | Not opened for half a year, by Spotlight's account, and nothing written to their data since     | To the Trash, with their leftovers |
| Leftovers                    | Named after an identifier no app, service or maker on this Mac goes by                          | To the Trash                      |
| Old downloads                | Came more than half a year ago, and neither opened nor changed since                            | To the Trash                      |
| Large files                  | Over 50 MB, apart by whether somebody used them within the year                                 | To the Trash                      |
| Duplicates                   | Same length, same ends, same content. Clones share their data and do not count                  | To the Trash, one always stays    |
| The Trash                    | It lies there already                                                                           | For good, after a second press    |

Whatever a scan claims, a cleaning removes only what lies strictly below the folders its kind belongs to, and never a folder every home has. A link goes as a link, never what it points to. An app goes first and its data after it, so one that stays keeps what it needs. An app that was opened since the scan stays, and so does the last copy of a file.

## Files on Disk

| **Path**                                                        | **Content**                                |
| --------------------------------------------------------------- | ------------------------------------------ |
| `~/Library/Application Support/Forcequitter/blocklist.json`      | Block rules, their disabled launchd jobs, launch counters |
| `~/Library/Preferences/ch.jexnator.forcequitter.plist`          | Two flags for first-run hints              |
| `~/Pictures/Forcequitter`                                       | Captures and recordings                    |

The files of the other modules are listed in [Architecture](architecture.md#files).
