# Limits

Forcequitter uses public interfaces and respects what macOS keeps for itself. Where a limit ends what a module can do, the module says so instead of working around it.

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
