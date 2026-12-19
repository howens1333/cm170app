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

## Recording

* **Menu bar popover:** live dB, a red recording indicator, elapsed time, and Start/Stop Recording.
  While recording, the menu bar also shows a red dot. Recording is owned by the app, not the popover, so it
  continues with the popover closed. Live monitoring is independent of recording.
* **Sampling:** one measurement every 5 seconds, stored with its exact timestamp the instant it is taken.
  If the meter is unavailable (unplugged, off) nothing is stored for that moment; no values are invented.
* **Schedule:** every **Sunday 6:00 AM to 1:00 PM** in the Mac's local time (follows DST and time zone changes),
  on by default, switchable in the History window; the setting is saved. The app registers as a login item on
  first launch (toggle "Open at login" in the History window) so the schedule works unattended.
* **History window** (popover > "History…"): list of recordings (date/time, Scheduled/Manual, duration), summary
  statistics for the selected recording, and **Export CSV…** (standard Save dialog).

### Recording rules
1. There is only ever one recording in progress (also enforced by a unique index in the database).
2. Launching during a window (e.g. 8:30 AM Sunday) starts a scheduled recording immediately; it still ends at 1:00 PM.
3. A scheduled recording stops exactly at 1:00 PM. A **manual** recording stops only when you stop it, even across a window.
4. If a manual recording is already running when 6:00 AM arrives, it is kept as that one manual session. No second session is created.
5. If you stop a recording during a window, the schedule stays quiet for the rest of that window (saved across relaunches).
6. Quitting the app finalizes the recording. After a crash or force quit, a scheduled recording interrupted less than
   2 minutes ago in the same window resumes; anything else is closed at its last stored sample.
7. While recording, the Mac is kept from idle-sleeping. A closed lid or a Mac that is asleep or off at 6:00 AM cannot record;
   it starts when the Mac wakes (if still within the window).

### Data and statistics
* Stored in SQLite at `~/Library/Application Support/CM170 Meter/recordings.sqlite` (local, no network). Readings are
  stored as integer tenths of a dB, exactly as the meter reports them.
* **Mean** is the *arithmetic* mean of the dB readings. dB is logarithmic, so this is not an energy average.
* **Leq** is the energy-based equivalent level: `10 * log10( mean( 10^(L/10) ) )` over the stored samples.
  Assumption: each reading represents the interval around it equally, so it is a sampled estimate and inherits the
  meter's weighting (dBA/dBC) and FAST/SLOW setting. Median, highest, lowest, count and duration come from the same rows.

### CSV layout
One sheet that opens in Excel, Numbers and Google Sheets: columns A-B are the data table (`Timestamp`, `dB Reading`,
one row per stored sample, real timestamps as local `yyyy-MM-dd HH:mm:ss`); columns D-E are the summary (recording date,
type, start, end, duration, sample count, mean, median, max, min, Leq, weighting, time zone).

## Layout
* `Sources/CM170Core`: protocol, parsing, polling/reconnect state machine, recording engine, schedule, statistics, CSV. Pure Swift, unit tested (`swift test`).
* `Sources/CM170Data`: SQLite storage.
* `Sources/CM170HID`: IOKit HID transport (macOS only).
* `Sources/CM170Meter`: menu bar UI (AppKit status item + NSPopover + SwiftUI) and `--probe`.
* `PROTOCOL.md`: how the protocol was reverse engineered, with addresses.

## Verification status
| Area | Status |
|---|---|
| Protocol, parsing, polling | Compiled on macOS; unit tests pass |
| Recording engine, schedule (incl. DST, overlap, restart), SQLite, statistics, CSV | Compiled on macOS; 52 unit tests pass on macOS and Linux |
| App launches, stays running, creates its database | Checked automatically on a macOS runner (no meter attached) |
| Popover / History window appearance and clicking through | **Not yet looked at by a person** |
| Real CM170 communication | **Untested** (use `--probe`) |
| Schedule actually firing on a Sunday, login item | **Untested in real time** |

The app never sends the meter's erase command or the unexplained `Q` command (a unit test asserts only `A`/`K` are sent).
