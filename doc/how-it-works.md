# How Forcequitter Works

Forcequitter ends a program the way macOS runs it: as a set of processes that launchd may keep restarting. This page describes what happens when you quit or block something. The code lives in `Sources/ForcequitterCore`.

- [What Counts as a Program](#what-counts-as-a-program)
- [The Three Verdicts](#the-three-verdicts)
- [Termination Sequence](#termination-sequence)
- [When a Program Resists](#when-a-program-resists)
- [The Sentinel](#the-sentinel)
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

## The Three Verdicts

| **Verdict** | **Used for**                     | **Signal**  | **launchd jobs of the program** | **Comes back**                          |
| ----------- | -------------------------------- | ----------- | ------------------------------- | --------------------------------------- |
| **Kill**    | Anything in a system location    | `SIGKILL`   | Untouched                       | When macOS needs it                     |
| **Quit**    | Third-party programs, _Force Quit_ | `SIGKILL` | Unloaded (`launchctl bootout`)  | At the next login, or when you start it |
| **Block**   | Third-party programs, _Block_    | `SIGKILL`   | Disabled, then unloaded         | Not until you unblock it                |

`SIGKILL` cannot be caught or ignored. Unloading the launchd job is what stops `KeepAlive` from starting the program again ten seconds later.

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

## Files on Disk

| **Path**                                                        | **Content**                                |
| --------------------------------------------------------------- | ------------------------------------------ |
| `~/Library/Application Support/Forcequitter/blocklist.json`      | Block rules, their disabled launchd jobs, launch counters |
| `~/Library/Preferences/ch.jexnator.forcequitter.plist`          | Two flags for first-run hints              |
