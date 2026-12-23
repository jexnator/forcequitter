# Development

The codebase is small on purpose and should stay that way: Swift 6 with strict concurrency, Swift Package Manager and a Makefile, no third-party dependencies, only APIs available since macOS 14. How the parts fit together is in [Architecture](architecture.md).

## Commands

```bash
make install      # Builds, signs, installs and starts the app
make test         # Unit and integration tests, they start and end throwaway processes
make test-system  # Adds tests that load a throwaway job into your launchd session
make assets       # Regenerates the icon and the README pictures from the real views
make footprint    # Measures memory, processor time, energy and wakeups of the installed app
```

`make install ARCHS="arm64 x86_64"` builds a universal app. Without a code signing certificate the build is signed ad hoc and has no [root access](root-access.md).

## Folders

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

What each target holds and may import is in [Architecture](architecture.md#targets).

## Checks on a Real Mac

The installed app says what it finds on the Mac it runs on. Each check reads only, unless its line says otherwise.

```bash
open -n -a Forcequitter --args --check-access ~/Desktop/check.txt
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

## Contributing

Fork the repository, create a branch with a descriptive name (`feature/vendor-grouping`), follow the structure and comment style that is there, make sure the tests pass, then open a pull request that explains the change and why it is needed.
