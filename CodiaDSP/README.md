# CodiaDSP for macOS

A native macOS tuning app for the Codia car DSP (USB HID, VID `0x28E9` / PID `0x028A`).
The protocol is documented in [`../PROTOCOL.md`](../PROTOCOL.md).

![The Tune page, connected to the built-in C6BS simulator](docs/tune.png)

The window has four pages, switched from the toolbar:

- **Tune**: channel strips with the master volume at the end (volume, mute, polarity, speaker type), the EQ graph with draggable bands and the bass/mid/treble boost shaded behind the curve, crossover and Sound FX (bass/mid/treble boost in 0.1 dB steps) in one panel, a fader bank grouped into Subwoofer / Mid-bass / Mid / Mid-high / Treble, time alignment on a right-hand-drive car diagram with each delay beside its speaker, and five preset banks.
- **Mixer**: which inputs feed each output, speaker assignment, and a fader console with a master fader.
- **Presets**: presets on the DSP, device info, noise gate, remote-out timing and configuration files.
- **Log**: every frame sent and received.

The channel count, EQ bands per output and delay range come from the model the DSP reports (ProId), using the Windows app's own database: a C6BS shows 6 outputs with 15 bands (9 on the two sub outputs), an A8BS 8 outputs with 31. Unknown ProIds are refused.

Clicking a channel strip, a speaker in the car or a delay row selects that output everywhere.
Every number field steps with ↑ / ↓ by its own increment (0.1 dB, 1 Hz, 0.01 Q, 0.02 ms or 0.5 cm), ten steps with Shift, and stays inside the model's limits.

**Preset banks.** Banks 1–5 on the Tune page are DSP slots 2–6 (slot 1 is the factory default; slot 7 is on the Presets page). The DSP itself stores EQ, delays and output levels. Crossover, master, bass/mid/treble and input routing are global on the device; the app keeps a copy of crossover, master and boosts for each slot in `~/Library/Application Support/CodiaDSP/preset-extras.json` and sends it again when you load that slot. Presets saved from the Windows app or another computer have no copy; the bank says so.

**Configuration files.** File › Import Configuration… (⌘O) and Export Configuration… (⌘E), also in the toolbar and on the Presets page. Files use the Windows app's own format (`.C6BSSet` for a C6BS, and so on), so a tune saved on Windows opens here and the other way round; name the file `.json` to export readable JSON instead. Import also takes the Windows app's "save all" files (`.C6BSSets`, pick one preset) and this app's automatic backups.

- Before anything changes you see which parts of the tune differ. The current settings are backed up first, and only the differences are applied.
- A file for another model is refused, and values outside the model's limits are listed and moved to the nearest allowed value.
- In dry run an import only changes the screen. When you then turn writes on, the app asks whether to send those changes or drop them.

| Part | What it is |
|---|---|
| `Sources/CodiaKit` | Protocol layer: frames, messages, model tables, IOKit HID transport, simulator. No UI. |
| `Sources/codia-probe` | Read-only command-line tool for the first hardware tests. |
| `Sources/CodiaDSPApp` | SwiftUI app. |
| `Tests/CodiaKitTests` | Includes 28 frames checked byte-for-byte against the original Windows DLL. |
| `Tests/CodiaDSPAppTests` | Import, export and dry run through the app's controller, against the simulator. |

## Build

```bash
swift test
```

To also check tune files saved by your own Windows app:

```bash
CODIA_TUNES=~/Documents/Codia swift test
```

```bash
./scripts/make-app.sh
```

This writes `build/CodiaDSP.app` and `build/codia-probe`. To try the app without hardware (the simulator starts with a demo tune):

```bash
open build/CodiaDSP.app --args --simulator 141
```

## First hardware test (read-only)

Connect the DSP over USB, then run these one at a time:

```bash
build/codia-probe list
```

```bash
build/codia-probe discover
```

```bash
build/codia-probe read --out first-read.json
```

`codia-probe` never sends a write command. If `list` shows the device but `discover` times out, save the output: it answers the open questions at the end of PROTOCOL.md (report size, reply format).

## Safety

- **Dry run is the default.** Edits are shown and logged in the Traffic Log but not sent to the DSP.
- To send writes, use the lock button in the toolbar. That needs a full read first, and a backup of the tune on the DSP is saved automatically to `~/Library/Application Support/CodiaDSP/Snapshots`.
- Before you enable writes for the first time, export a backup of your tune from the Windows app and keep that app available (Parallels or a PC) as a fallback.
- Every value is clamped to the Windows app's own ranges: its database, or its controls where those differ (EQ ±15 dB, output and master levels up to +6 dB).
- Firmware update, preset delete/copy and the MCU_EXP commands are never sent. The code refuses them.
- Preset slot 1 (the factory default) can't be overwritten.
