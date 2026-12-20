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

The helper answers typed calls and nothing else: no shell, no generic file access. Each module declares its own calls; the process module has two.

| **Request**   | **Input**                         | **Effect**                                                                 |
| ------------- | --------------------------------- | -------------------------------------------------------------------------- |
| **Terminate** | A program path and a verdict      | Runs the same termination as the app, as root, see [How It Works](how-it-works.md) |
| **Restore**   | launchd job labels                | Re-enables jobs in the system domain when you unblock a program and loads them again from `/Library/LaunchDaemons` |

It exits 30 seconds after its last request. No root process stays behind.

## Trust Model

| **Risk**                                         | **Measure**                                                                                              |
| ------------------------------------------------ | -------------------------------------------------------------------------------------------------------- |
| Another program talks to the helper              | XPC drops every request whose sender is not signed by the same team under the app's identifier            |
| Another program poses as the helper              | The app applies the same check to the helper before it sends anything                                     |
| A request names more than one program            | Bundles match their contents, everything else matches one exact executable; directories never match       |
| A request targets the login session              | `launchd`, `kernel_task`, `WindowServer` and `loginwindow` are refused by the code both sides share        |
| A process claims to be someone else's launchd job | Jobs are looked up in launchd by process ID, never read from the process itself                          |
| A crafted job label addresses a whole domain     | Labels that are empty or contain `/`, spaces or control characters never reach `launchctl`                |

The team identifier is read from the signature at run time. Nothing in the source is tied to one developer account.

## Turning It Off

Press _Turn off_ next to _Root access_ under _Modules and settings_, or switch Forcequitter off under _Login Items & Extensions_. `make uninstall` does it for you and lifts all blocks first.
