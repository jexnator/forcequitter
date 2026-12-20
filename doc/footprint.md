# Footprint

What Forcequitter costs while it runs. Measured on the installed app, not estimated.

```bash
make install
make footprint
```

`tools/footprint.swift` reads the kernel's own accounting of the process (`proc_pid_rusage`): memory footprint, processor time and wakeups. It measures twice: with a clean state in a folder of its own, and with the settings of the Mac it runs on. Leave the Mac alone meanwhile, because every process that starts wakes the block list watch.

## Latest Measurement

MacBook Pro (M1 Pro), macOS 27.2, release build for arm64. Modules switched on: Processes, Displays, Tools, Launcher. One program on the block list.

| State                     | Memory  | Processor time        | Wakeups      |
| ------------------------- | ------- | --------------------- | ------------ |
| Idle, panel never opened  | 18.0 MB | 1.3 ms in 60 s        | 4 in 60 s    |
| Panel open on Processes   | 32.4 MB | 1.3 % of one core     | 13 in 15 s   |
| Idle after the panel closed | 31.5 MB | 5.7 ms in 60 s      | 3 in 60 s    |

| Part                 | Size    |
| -------------------- | ------- |
| App bundle           | 2.2 MB  |
| `Forcequitter`       | 1.4 MB  |
| `ForcequitterHelper` | 0.4 MB  |

With a clean state (nothing blocked, default modules) the numbers are the same within a megabyte and a millisecond.

## How It Developed

| Build                                              | Bundle | Idle                                  | Panel open        |
| -------------------------------------------------- | ------ | ------------------------------------- | ----------------- |
| Force quit and block list only                     | 1.3 MB | 17 MB, no processor use               | 33 MB, about 1 %  |
| Shell with Processes, Displays, Tools and Launcher | 2.2 MB | 18 MB, 1 ms and 4 wakeups per minute  | 32 MB, 1.3 %      |

## What the Numbers Rest On

| Rule                         | Effect                                                                                     |
| ---------------------------- | ------------------------------------------------------------------------------------------ |
| A module that is off is a value | Three more modules cost nothing while idle                                              |
| One clock, only while seen   | The only timer is the refresh of the list on screen, every two seconds                     |
| Events instead of polling    | Blocked programs, display changes, sleep and audio changes are reported by macOS           |
| Batches under load           | The block list watch takes process events at most ten times a second, however many start   |
| The panel exists while open  | Its window and its views are given back when it closes                                     |
