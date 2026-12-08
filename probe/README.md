# probe

Small command-line tools used while working out how the Epomaker Split 70
answers VIA requests over raw HID. They aren't part of the app.

| File          | What it does                                                    |
| ------------- | --------------------------------------------------------------- |
| `main.swift`  | Finds the VIA interface (usage page `0xFF60`, usage `0x61`) and sends `GET_PROTOCOL_VERSION`. |
| `sweep.swift` | Sends a range of commands and prints the replies.               |
| `wake.swift`  | Checks how the keyboard answers after the Mac wakes.            |

Build one with `swiftc probe/main.swift -o probe/probe` and run it with the
keyboard plugged in. The vendor and product IDs are at the top of each file.
