# Footprint

What Forcequitter costs while it runs. Measured on the installed app, not estimated.

```bash
make install
make footprint
```

`tools/footprint.swift` reads the kernel's own accounting of the process (`proc_pid_rusage`): memory footprint, processor time and wakeups. It measures twice: with a clean state in a folder of its own, and with the settings of the Mac it runs on. Leave the Mac alone meanwhile, because every process that starts wakes the block list watch.

## Latest Measurement

MacBook Pro (M1 Pro) with an external display, macOS 27.2, release build for arm64.

Clean state: Processes and the Launcher on, nothing blocked.

| State                       | Memory  | Processor time     | Wakeups    |
| --------------------------- | ------- | ------------------ | ---------- |
| Idle, panel never opened    | 17.7 MB | 1.7 ms in 60 s     | 5 in 60 s  |
| Panel open on Processes     | 31.5 MB | 1.2 % of one core  | 12 in 15 s |
| Idle after the panel closed | 30.6 MB | 6.7 ms in 60 s     | 4 in 60 s  |

Every module on, four readings in the menu bar, the Mac's keys routed to the displays.

| State                               | Memory  | Processor time     | Wakeups     |
| ----------------------------------- | ------- | ------------------ | ----------- |
| Idle, a display on                  | 37 to 40 MB | 580 to 870 ms in 60 s | 150 to 170 in 60 s |
| Panel open on Processes             | 54 MB   | 1.6 to 1.9 % of one core | 22 to 32 in 15 s |
| Idle, every display asleep          | 17.9 MB | 0.4 ms in 30 s     | 3 in 30 s   |

What is spent while idle is the readings in the menu bar: a look at the machine every four seconds and a new picture when something moved. How often that is depends on the machine, hence the range over three runs. Without readings in the menu bar the idle rows equal the clean state.

The displays were asleep while this was measured. The first two rows were taken with the clock kept running, which is what the app does while a display is on; whatever macOS itself adds for a menu bar that is visible is not in them.

| Part                 | Size    |
| -------------------- | ------- |
| App bundle           | 6.6 MB  |
| `Forcequitter`       | 4.7 MB  |
| `ForcequitterHelper` | 1.1 MB  |

## What a Change in the Menu Bar Costs

The first measurement with readings in the menu bar showed 2.7 seconds of processor time a minute. Almost none of it was reading the machine. macOS draws a status item again for the menu bar of every display each time it changes, and that costs about the same whatever the picture is made of:

| Picture given to the status item, changed 30 times | Processor time per change |
| -------------------------------------------------- | ------------------------- |
| None changed                                       | 0.4 ms                    |
| Bitmap at the sharpness of the screen, 330 points  | 47 ms                     |
| The same as a template                             | 49 ms                     |
| Drawn by a handler                                 | 45 ms                     |
| A fifth as wide                                    | 40 ms                     |

So the menu bar is changed less often, not drawn differently: see the rule in [Architecture](architecture.md#zero-idle-cost).

## How It Developed

| Build                                              | Bundle | Idle                                  | Panel open        |
| -------------------------------------------------- | ------ | ------------------------------------- | ----------------- |
| Force quit and block list only                     | 1.3 MB | 17 MB, no processor use               | 33 MB, about 1 %  |
| Shell with Processes, Displays, Tools and Launcher | 2.2 MB | 18 MB, 1 ms and 4 wakeups per minute  | 32 MB, 1.3 %      |
| Fourteen modules, two of them on                   | 6.6 MB | 18 MB, 2 ms and 5 wakeups per minute  | 32 MB, 1.2 %      |
| Fourteen modules, all on, readings in the menu bar | 6.6 MB | 40 MB, 0.6 to 0.9 s per minute; nothing while the displays sleep | 54 MB, 1.9 % |

## What the Numbers Rest On

| Rule                            | Effect                                                                                       |
| ------------------------------- | -------------------------------------------------------------------------------------------- |
| A module that is off is a value | Three more modules cost nothing while idle                                                   |
| One clock, only while seen      | The only timer is the refresh of the list on screen, every two seconds                       |
| Events instead of polling       | Blocked programs, display changes, sleep and audio changes are reported by macOS             |
| Batches under load              | The block list watch takes process events at most ten times a second, however many start     |
| The panel exists while open     | Its window and its views are given back when it closes                                       |
| Nothing for dark displays       | The one clock rests while every display sleeps, also for an app started behind a dark screen |
| The menu bar only for news      | Readings there change when something moved, a recording shows that it runs, not its seconds  |
| A look is a look                | Radar knocks, asks and listens for the seconds of a look and keeps nothing open between two  |
