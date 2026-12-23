# Footprint

What Forcequitter costs while it runs. Measured on the installed app, not estimated.

```bash
make install
make footprint
```

`tools/footprint.swift` reads the kernel's own accounting of the process (`proc_pid_rusage`): memory footprint, processor time, energy and wakeups. It measures twice: with a clean state in a folder of its own, and with the settings of the Mac it runs on. Leave the Mac alone meanwhile, because every process that starts wakes the block list watch.

## Latest Measurement

MacBook Pro (M1 Pro) with an external display, macOS 27.2, release build for arm64.

Clean state: Processes and the Launcher on, nothing blocked.

| State                       | Memory      | Processor time           | Energy               | Wakeups        |
| --------------------------- | ----------- | ------------------------ | -------------------- | -------------- |
| Idle, panel never opened    | 18 MB       | 0.3 to 1.2 ms in 60 s    | 0.0 mJ in 60 s       | 2 to 4 in 60 s |
| Panel open on Processes     | 35 MB       | 1.4 to 1.5 % of one core | 125 mJ in 10 s       | 5 to 7 in 10 s |
| Idle after the panel closed | 33 to 35 MB | 3 to 8 ms in 60 s        | Up to 1 mJ in 60 s   | 3 to 9 in 60 s |

Every module on, four readings in the menu bar, the Mac's keys routed to the displays.

| State                       | Memory      | Processor time           | Energy                | Wakeups            |
| --------------------------- | ----------- | ------------------------ | --------------------- | ------------------ |
| Idle, a display on          | 37 to 41 MB | 490 to 710 ms in 60 s    | 590 mJ in 60 s        | 100 to 170 in 60 s |
| Panel open on Processes     | 59 MB       | 2.1 to 2.6 % of one core | 180 to 250 mJ in 10 s | 17 to 36 in 10 s   |
| Idle after the panel closed | 52 to 55 MB | 760 ms in 60 s           | 550 mJ in 60 s        | 207 in 60 s        |
| Idle, every display asleep  | 19 MB       | 1.1 to 1.5 ms in 60 s    | 0.0 mJ in 60 s        | 4 in 60 s          |

What is spent while idle is the readings in the menu bar: a look at the machine every four seconds and a new picture when something moved. How often that is depends on the machine, hence the range over several runs. Without readings in the menu bar the idle rows equal the clean state.

The displays were asleep while this was measured. The rows for an open panel and for a display that is on were taken from a copy whose clock keeps running, which is what the app does while a display is on. That copy has no root access, so every look also starts `ps`, which takes another 10 ms of its own; whatever macOS adds for a menu bar that is visible is not in them. The first time the panel opens after a start costs about 0.9 J once, for type and symbols.

| Part                 | Size    |
| -------------------- | ------- |
| App bundle           | 8.3 MB  |
| `Forcequitter`       | 6.0 MB  |
| `ForcequitterHelper` | 1.2 MB  |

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

## What a Look at the Processes Costs

The list learned to show load, memory and who does not answer, and took 70 % more work for it. Taking it apart showed that the new readings were the small part. Most went into telling which program each of 900 processes belongs to:

| Part of a look, in million instructions | Before | Now  | What changed                                                                       |
| --------------------------------------- | ------ | ---- | ---------------------------------------------------------------------------------- |
| Table of processes and their paths      | 14.5   | 14.5 | Nothing: that is the kernel                                                        |
| Grouping into programs, sorted by name  | 99     | 19   | Paths are read by the byte. Names go through a cheap order before the one of the Finder, which leaves 800 comparisons of 10,000 |
| The report of `ps`                      | 26     | 10   | Read by the byte                                                                   |
| The whole look                          | 155    | 52   |                                                                                    |

The main thread was held up for 283 ms in 14 seconds of an open list, 257 of them waiting for macOS to say how root access stands and what each running app is. With both asked in the background it is 24 ms.

The list now takes a quarter less energy than before it knew any of this: 125 mJ in ten seconds against 171.

## How It Developed

| Build                                              | Bundle | Idle                                  | Panel open        |
| -------------------------------------------------- | ------ | ------------------------------------- | ----------------- |
| Force quit and block list only                     | 1.3 MB | 17 MB, no processor use               | 33 MB, about 1 %  |
| Shell with Processes, Displays, Tools and Launcher | 2.2 MB | 18 MB, 1 ms and 4 wakeups per minute  | 32 MB, 1.3 %      |
| Fourteen modules, two of them on                   | 6.6 MB | 18 MB, 2 ms and 5 wakeups per minute  | 32 MB, 1.2 %      |
| Fourteen modules, all on, readings in the menu bar | 6.6 MB | 40 MB, 0.6 to 0.9 s per minute; nothing while the displays sleep | 54 MB, 1.9 % |
| Every module gone through once more, two of them on | 8.3 MB | 18 MB, 1 ms and 4 wakeups per minute | 35 MB, 1.5 %      |
| The same, all on, readings in the menu bar         | 8.3 MB | 41 MB, 0.5 to 0.8 s per minute; nothing while the displays sleep | 59 MB, 2.6 % |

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
| A look is a look                | Radar knocks and listens for a few seconds, again every 30 s while on screen, else never     |
| The main thread only draws      | At every beat the reading, and every question macOS takes its time with, runs in the background |
| Small code before fast code     | The release build is made for size (`-Osize`): a seventh smaller, and no slower where it was measured |
