# Root Access

Most menu bar apps run as your user and need no special rights. Daemons that run as root do. For those, Forcequitter ships a small helper that macOS starts as root on demand. It is off until you turn it on.

- [Requirements](#requirements)
- [Turning It On](#turning-it-on)
- [What the Helper Does](#what-the-helper-does)
- [Trust Model](#trust-model)
- [Turning It Off](#turning-it-off)

## Requirements

The helper only works in a build that is signed with an Apple-issued certificate. `make` picks the first code signing identity in your keychain and falls back to an ad hoc signature without one.

| **Signature**                                   | **Force quit and block your own processes** | **Root access**                         |
| ----------------------------------------------- | ------------------------------------------- | --------------------------------------- |
| **Apple Development** or **Developer ID**       | Yes                                         | Yes                                     |
| **Ad hoc** (no certificate)                     | Yes                                         | No, the lock in the panel is crossed out |

Xcode creates an Apple Development certificate for any Apple ID under _Settings › Accounts › Manage Certificates_. Check what you have:

```bash
security find-identity -v -p codesigning
```

To choose a specific identity:

```bash
make install IDENTITY="Developer ID Application: Your Name (TEAMID)"
```

## Turning It On

1. **Install the app** in `/Applications` with `make install`, and use that copy rather than the one in the build folder: the approval belongs to the app you keep.

2. **Click the lock** at the top right of the panel, or press _Turn on_ next to _Root access_ under _Modules and settings_.

3. **Allow Forcequitter** in _System Settings › General › Login Items & Extensions_. macOS asks for Touch ID or your password here. This is the only authentication; Forcequitter never sees it.

4. **Open the panel again.** The lock is open and tinted. Programs tagged `root` can now be ended and blocked.

## What the Helper Does

The helper answers typed calls and nothing else: no shell, no generic file access. Each module declares its own calls, and only what can be decoded into one of them reaches the helper's code.

| **Module**    | **Request**                 | **Input**                              | **Effect**                                                                 |
| ------------- | --------------------------- | -------------------------------------- | -------------------------------------------------------------------------- |
| **Processes** | Terminate                   | A program path and a verdict           | Runs the same termination as the app, as root, see [How It Works](how-it-works.md) |
| **Processes** | Restore                     | launchd job labels                     | Re-enables jobs in the system domain when you unblock a program and loads them again from `/Library/LaunchDaemons` |
| **Processes**, **Telemetry**, **Battery** | Usage           | Your user identifier                   | Reads processor time and memory of the processes that are not yours. Changes nothing |
| **Tools**     | Power                       | A power source and named switches      | Sets those switches of `pmset` to 0 or 1 for quiet sleep, nothing else     |
| **Boost**, **Battery** | Energy             | One of the energy modes per power source | Sets High Power Mode for as long as a boost lasts, and Low Power Mode    |
| **Fans**, **Boost** | Hold, release, report | A fan plan                             | Holds fan speeds within the limits the fans report, with the [heat as guard](how-it-works.md#fans-and-their-guard) |
| **Battery**   | Drain, stop, report         | A level in percent                     | Runs on battery down to that level although plugged in                     |
| **Lockdown**  | Block, unblock, Wi-Fi, report | Nothing, or on and off               | Loads a rule that blocks all traffic into its own anchor of the packet filter, or takes it out |
| **Radar**     | Neighbours, fence           | Addresses that were checked one by one | Reads the neighbour table; shuts exactly those addresses out of this Mac in its own anchor |

A fan plan, a discharge and a fence are held for whoever asked: each ends when that connection ends, and a marker lets the helper clean up after a crash. A seal is the exception on purpose: quitting the app must not be a way out of a lockdown, so it stays in force until it is lifted in the app or by `Forcequitter --reset`. The helper exits 30 seconds after its last request once nothing is held. No root process stays behind.

## Trust Model

| **Risk**                                         | **Measure**                                                                                              |
| ------------------------------------------------ | -------------------------------------------------------------------------------------------------------- |
| Another program talks to the helper              | XPC drops every request whose sender is not signed by the same team under the app's identifier            |
| Another program poses as the helper              | The app applies the same check to the helper before it sends anything                                     |
| A request names more than one program            | Bundles match their contents, everything else matches one exact executable; directories never match       |
| A request targets the login session              | `launchd`, `kernel_task`, `WindowServer` and `loginwindow` are refused by the code both sides share        |
| A process claims to be someone else's launchd job | Jobs are looked up in launchd by process ID, never read from the process itself                          |
| A crafted job label addresses a whole domain     | Labels that are empty or contain `/`, spaces or control characters never reach `launchctl`                |
| A request smuggles a rule into the packet filter | Only single addresses that parse as such reach `pfctl`, each in a rule the helper writes itself            |
| Rules of other software are damaged              | Both anchors are hooked in next to what is there and taken out again; the fence yields to foreign rules    |
| Something stays held after the app is gone       | Fans, a discharge and the fence are tied to the connection of the app that asked and released when it ends |

The team identifier is read from the signature at run time. Nothing in the source is tied to one developer account.

## Turning It Off

Press _Turn off_ next to _Root access_ under _Modules and settings_, or switch Forcequitter off under _Login Items & Extensions_. `make uninstall` does it for you and lifts all blocks first.
