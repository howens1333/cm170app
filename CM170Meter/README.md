# CM170 Meter: Galaxy Audio CM170 menu bar app (macOS)

Shows the live dB reading of a Galaxy Audio CM170 over USB. Menu bar icon (with the live number while
connected) -> click for a popover with the reading, weighting (dBA/dBC), FAST/SLOW and over/under-range.
Handles unplug / replug / meter powered off.

Requires macOS 13+ and Xcode or the Swift 5.9+ command line tools.

## Run it
```bash
./Scripts/build-app.sh
open "build/CM170 Meter.app"
```
(or `open Package.swift` in Xcode and run the `CM170Meter` scheme.)

## Build on GitHub (no local Xcode needed)
Push this folder to a GitHub repo (as the repo root), open the **Actions** tab, and run "Build macOS app"
(it also runs on every push). When it finishes, download the `CM170Meter-macOS` artifact, unzip it, then:
```bash
xattr -dr com.apple.quarantine "CM170 Meter.app"   # needed because the app is ad-hoc signed, not notarized
open "CM170 Meter.app"
```
If the build fails, the log shows the compiler errors; paste them to me.

## First thing to do: the probe
This was developed without access to the hardware, so verify the link first:
```bash
"build/CM170 Meter.app/Contents/MacOS/CM170Meter" --probe        # 20 polls
```
It prints the device's report sizes, the identify reply, and raw 32-byte frames with the decoded dB.
Compare the number with the meter's display. If anything is off, send me that output.

If it reports **Access denied**, add the app (or Terminal for the probe) in
System Settings > Privacy & Security > Input Monitoring and re-plug the meter.

## Layout
* `Sources/CM170Core`: protocol, parsing, polling/reconnect state machine. Pure Swift, unit tested (`swift test`).
* `Sources/CM170HID`: IOKit HID transport (macOS only).
* `Sources/CM170Meter`: menu bar UI (AppKit status item + NSPopover + SwiftUI) and `--probe`.
* `PROTOCOL.md`: how the protocol was reverse engineered, with addresses.

## Verification status
| Area | Status |
|---|---|
| Protocol framing, parsing, state machine | Compiled + 16 unit tests pass (Linux, against a simulated device) |
| IOKit transport | Type-checked against API stubs only; **never compiled with the real macOS SDK, never run** |
| Menu bar UI | **Not compiled or run** |
| Communication with a real CM170 | **Untested** |

The app never sends the meter's erase command or the unexplained `Q` command (a unit test asserts only `A`/`K` are sent).
