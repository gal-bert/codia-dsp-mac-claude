# Codia Car DSP — USB HID protocol

Reconstructed from the decompiled Windows app (`Car DSP.exe` v3.6.3, 2019-10-29, and `DevOpt.dll`) plus the
parameter tables in `database.dll`. Every frame layout below was checked by running the **original**
`DevOpt.dll` serializer (`FrameBuild.PackageFrame`) under .NET on macOS: see `tools/golden/` and
`tools/golden/golden_frames.tsv`. Nothing here has been checked against real hardware yet.

Source references are to files under `src/` (ILSpy output).

## 1. Transport

| Item | Value | Source |
|---|---|---|
| USB class | HID, no custom driver | `DevOpt/HIDDevice.cs` |
| VID / PID | `0x28E9` / `0x028A` | `UsbDataSend.cs` (`USB_VENDOR_ID = 10473`, `USB_PRODUCT_ID = 650`) |
| Interface | `PreferredInterface = 0x100` → match on VID/PID only, first HID interface found | `UsbDataSend.USBConect` |
| Report ID | none (Windows byte 0 = `0x00`) | `SpecifiedDevice.SendData/WriteData` |
| Report size | read at runtime from `HidP_GetCaps`; code clears 65-byte buffers, so **64-byte** payload is expected. Confirm with `ioreg` (`MaxOutputReportSize`). | `HIDDevice.Initialise`, `UsbDataSend.usb_OnDataRecieved` |
| Reads | async interrupt-IN reads; report-ID byte is stripped before parsing | `HIDDevice.BeginAsyncRead`, `DataRecievedEventArgs` |

**Sending a frame** (`SpecifiedDevice.WriteData`): split the frame into chunks of `OutputReportLength − 1`
(= 64) bytes, zero-pad the last chunk, send each as an output report with report ID 0. On macOS that is
`IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, 0, chunk, 64)`.

**Receiving** (`UsbDataSend.usb_OnDataRecieved`): append 64-byte input reports to a buffer. On the first
chunk, start at the first `0x55`. Once ≥ 8 bytes are buffered, read `wordCount` at offset 4; the frame is
complete at `8 + 4·wordCount + 4` bytes (trailing padding ignored). Validate the checksum, dispatch,
clear the buffer.

## 2. Frame format

All multi-byte fields are **little-endian**. Floats are IEEE-754 `float32`.

```
offset  size  field
0       1     0x55  (sync)
1       1     ProductID   (0xFF in discovery broadcast; afterwards the value from the device's reply)
2       1     DevAddr     (0xFF in discovery; afterwards from reply, normally 0)
3       1     FunIndex    (command, see §3)
4       4     wordCount   = payloadBytes / 4   (uint32)
8       4·n   payload     (the C# struct marshalled with LayoutKind.Sequential, default packing)
8+4n    4     checksum    (uint32)
```

**Checksum** (`FrameBuild.CalculateCRC`): `sum = wordCount + Σ payload[i] as uint32 LE words` (mod 2³²);
`checksum = (~sum + 1) = −sum mod 2³²`. The header bytes 0–3 are not covered.

Empty payload structs (`ProBroadcast`, `ProPresetInfoGet`) marshal to 1 byte, so `wordCount = 0`, no payload
is written, and the checksum is `0`.

Example (`online_test`, from the Windows app's own error log in `database.dll`):
`55 8D 00 02 | 02 00 00 00 | 00×8 | FE FF FF FF`.

## 3. Function codes (`DevOpt/CFunIndex.cs`)

| Fun | Name | Request payload | Reply | Timeout / retry |
|---|---|---|---|---|
| 1 | ACK | — | `ProAck`: 8 bytes `ProBase` + `uint32 ErrType` | — |
| 2 | Link status / online test | `ProOnlineTest` (8 zero bytes) | any valid frame | 300 ms, 1 retry |
| 3 | Device-info get (discovery) | none; header `55 FF FF 03` | `ProDevInf` (fun 3) | 150 ms, no retry |
| 5 | DSP module get (AM_GET) | module struct with current values | same struct filled in (fun 5) | 750 ms, 1 retry |
| 6 | DSP module set (AM_SET) | module struct | ACK | 750 ms, 1 retry |
| 7 | Preset info get | none | `ProPresetInfo` (fun 7) | 750 ms |
| 8 | Preset info set (boot preset) | `ProPresetLoad {LoadNo}` | ACK | 750 ms |
| 9 | Preset name get | `ProPresetSave {PresetNo, name=0}` | `ProPresetSave` (fun 9) | 750 ms |
| 10 | Preset save (store live state to slot) | `ProPresetSave {PresetNo, char[20] name}` | ACK | 750 ms |
| 11 | Preset load (recall slot) | `ProPresetLoad {LoadNo}` | ACK | **3000 ms, no retry** |
| 12 | Preset delete | `ProDelPreset {Valid}` | — | not used by the UI |
| 13 | Preset write/copy | `ProPresetCopy {PresetNo, SaveFlag}` | ACK | **5000 ms, no retry** |
| 14 | Channel PEQ get (all bands of one output) | `ProChnPeq` (see §4.3) | `ProChnPeq` (fun 14) | 750 ms |
| 15 | Channel PEQ set | `ProChnPeq` | ACK | 750 ms |
| 16 | EQ reset (one channel) | `ProEqRest {Channel,0,0,0}` | ACK | 750 ms |
| 17 | EQ bypass all (one channel) | `ProEqBp {Channel,Bypass,0,0}` | ACK | 750 ms |
| 18 | MCU module get | MCU module struct | same struct (fun 18) | 750 ms |
| 19 | MCU module set | MCU module struct | ACK | 750 ms |
| 20 | Delays get (all outputs) | `ProDelays` header only | `ProDelays` (fun 20) | 750 ms |
| 21 | Delays set (all outputs) | `ProDelays` with list | ACK | 750 ms |
| 22/23 | MCU_EXP set/get | — | — | **not used by Car DSP; do not send** |

The app sends **one frame at a time** and waits for any valid reply before sending the next
(`UsbDataSend.Send`). The reply FunIndex for writes is assumed to be 1 (ACK); the app does not actually
check it, any frame with a valid checksum counts as success. A missing reply after the retry marks the
device offline.

## 4. Payload structs

Sizes are `Marshal.SizeOf` values measured from the original assembly (`tools/golden/sizes.txt`).

### 4.1 Module headers

```
DevModule (4)  : uint16 Index (= mdindex), uint8 Pindex (preset slot; 0 = live), uint8 0
McuModule (4)  : uint16 Index (= mdindex), uint8 0, uint8 0
ProBase   (8)  : Preset{uint16 0, uint8 Index, uint8 0} + DevModule
```

`Index` is the **mdindex** from the `ModIndex` table for the connected model (§5). The reply is parsed by
looking up `(mdindex = payload[0..1], funget = FunIndex)` in that table.

### 4.2 DSP modules (fun 5 get / fun 6 set)

| Module | Struct (bytes) | Body |
|---|---|---|
| GAIN | `ProGain` (12) | DevModule + `float Value(dB)`, `u8 Mute(1=muted)`, `u8 Phase(1=normal, 0=inverted)`, `u8 0`, `u8 0` |
| DELAY | `ProDelay` (12) | DevModule + `float Time(ms)`, `u8 Bypass(1=bypass)`, `u8 0 ×3` |
| PEQ (single band) | `ProPeq` (20) | DevModule + `u32 Fc(Hz)`, `float Gain(dB)`, `float Q`, `u8 Type`, `u8 Bypass`, `u8 0 ×2` |
| DELAYMODE | `ProDelayMd` (12) | DevModule + `u32 Mode`, `i16 PX`, `i16 PY` (listening-position UI coordinates) |
| PEAK_DRC | `ProPeakDrc` (24) | DevModule + `float Thrd`, `float Ratio`, `u32 Hold`, `u32 Release`, `u32 Knee` |
| *_BPS | `ProBypass` (8) | DevModule + `u32 BpValue` |

PEQ `Type`: the Windows UI only ever writes `0` (peaking). Values 1–2 are allowed by the table but their
meaning is unconfirmed (likely shelves); the Mac app sends 0 only.

### 4.3 Array frames (built by hand in `FrameBuild`)

```
ProChnPeq  (fun 14/15): u8 Pindex, u8 ChnId (output number), u8 Count, u8 0, Peq[Count]
           Peq (16)   : u32 Fc, float Gain, float Q, u8 Type, u8 Bypass, u8 0, u8 0
           The get request also carries the full band list (current values).
ProDelays  (fun 20/21): u8 Pindex, u8 Count, u8 0, u8 0, then (set only) Delay[Count]
           Delay (8)  : float Time(ms), u8 Bypass, u8 0 ×3
ProMixers  (fun 18/19): u8 Mindex (= MIXERS mdindex), u8 0 ×3, then (set only) u16 MixList[outputs]
           MixList[o] is a bitmask: bit i set ⇒ input i is routed to output o.
```

Reply parsing (`DataReceive.RestoreChnEq / RestoreDelays / RestoreMixs`): ChnId at frame[9], Count at
frame[10], bands from frame[12]; delay count at frame[9], delays from frame[12]; mixer words from frame[12].

### 4.4 MCU modules (fun 18 get / fun 19 set)

| Module | Struct (bytes) | Body |
|---|---|---|
| HPF / LPF | `ProHlpf` (12) | McuModule + `u32 Fc(Hz)`, `u8 Type`, `u8 Bypass(1=bypass)`, `u8 0 ×2` |
| MCUGAIN (master) | `ProMcuGain` (12) | McuModule + Gain (as GAIN) |
| NG (noise gate) | `ProMcuNg` (28) | McuModule + `float Thrd(dB)`, `float Ratio`, `u32 Hold`, `u32 Attack(ms)`, `u32 Release(ms)`, `u32 Knee` |
| BOOSTER (Treble/Mid/Bass) | `ProBooster` (8) | DevModule + `float Value(dB)` |
| REMOUT | `ProRemOut` (8) | McuModule + `u16 TimeOn(ms)`, `u16 TimeOff(ms)` |
| OUTMODE | `ProOutMd` (8) | McuModule + `u8 Chn`, `u8 Site`, `u8 Side`, `u8 Speaker` |
| AUXMODE | `ProAuxMd` (8) | McuModule + `u32 Mode` |
| IN_MODE | `ProInputMode` (8) | McuModule + `u32 Mode` |

HPF/LPF `Type` is the **index** into the model's `Param.fixedval` name list (`Frm005.cs:467`), e.g. for
ProId 141: 0 BW 6, 1 BW 12, 2 BW 18, 3 BW 24, 4 BW 36, 5 BW 48, 6 Bessel 6 … 11 Bessel 48, 12 LR 12,
13 LR 24, 14 LR 36, 15 LR 48 (dB/oct). The hex codes after `|` are used only for drawing curves.

OUTMODE labels (`AppCommon.SetOutName`): Site 0 Front, 1 Rear, 2 Centre; Side 1 L, 2 R; Speaker 0 OFF,
1 Woofer, 2 Mid, 3 MidBass, 4 Tweeter, 6 Mid-Hi, 7 Full, 8 Subwoofer.

### 4.5 System structs

```
ProDevInf (20)    : u8 ProId, u8 DevAddr, u8 0, u8 0, DevVer{u8,u8,u16}, DevDate{u16 Year,u8 Month,u8 Day}, DevSN{u32,u32}
ProPresetInfo (12): u32 StartUp (boot preset), u32 Valid (bit n ⇒ slot n is in use), u32 Current
ProPresetSave (24): u32 PresetNo, char[20] name (1 byte/char, space-padded)
ProPresetLoad (4) : u32 LoadNo
ProPresetCopy (8) : u32 PresetNo, u32 SaveFlag
```

## 5. Model tables (`database.dll` → `db/*.csv`)

`database.dll` is an Access/Jet 4 database. The app loads, for every enabled model in `DevList`:

- `ModIndex(module, channel, proid, mdindex, xh, funget)`: the address map. `funget` 5 = DSP module
  (get 5/set 6), 18 = MCU module (get 18/set 19). `xh` is the PEQ band number.
- `Param(module, parmname, chntype, datatype, unit, fixedval, valrange, min, max, defvalue, step, …)`:
  ranges, defaults (comma-separated per channel or band) and enum lists.

| ProId | Model | Outputs | PEQ bands per output |
|---|---|---|---|
| 141 | A6BS | 6 | 31 ×6 |
| 142 | F6BS | 6 | 15,15,15,15,9,9 |
| 143 | F8BS | 8 | 31 ×6, 15, 15 |
| 28 | F8BS (older id) | 8 | 31 ×6, 15, 15 |
| 144 | A8BS | 8 | 31 ×8 |
| 145 | C4BS | 4 | 15 ×4 |
| 148 | S6BS | 6 | 31 ×6 |
| 149 | A48BS | 8 | 31 ×8 |
| 153 | C6BS | 6 | 15,15,15,15,9,9 |
| 160 | C6LBS | 6 | 31,31,15,15,9,9 |

The connected model is identified by `ProDevInf.ProId` in the fun-3 reply. **Unknown ProId ⇒ do not
write anything.**

Example ranges for ProId 141: GAIN −60…+15 dB (but see below); DELAY 0…25 ms (Fs = 48 kHz); PEQ Fc 20…22000 Hz, Gain −6…+6 dB (see below),
Q 0.27…15; HPF/LPF Fc 20…22000 Hz; NG threshold −120…−60 dB; BOOSTER −6…+6 dB; REMOUT 0…10000 ms.

**Where the controls differ from the table.** The Windows app sets some limits in code and ignores the table:
EQ faders are ±15 dB (`Frm002.InilitEqControl`; tunes saved by the app do hold +6.4 dB bands), output and master
faders stop at +6 dB (`Frm001`), and a cleared speaker type is sent as OUTMODE site/side/speaker 0/0/0. The Mac app
follows the controls (`ModelCatalog.controlLimits`).

## 6. Sequences

**Connect** (`FrmMain_Load`, `tm_Elapsed`, `InitiEvents`, `ReadForAck` case 0):
1. Open the HID device. Send discovery `55 FF FF 03 00000000 00000000` (retry every ~1.5 s while offline).
2. Reply fun 3 → `ProDevInf`. Take `ProductID`/`DevAddr` from the reply header and use them from now on.
   Look up `ProId` in `DevList`; load its `ModIndex` and `Param`.
3. Send fun 7 (preset info). Reply gives boot/current preset and the valid-slot bitmask.
4. Read everything (`AppCommon.GetDevParam(…, 5, 0, true)` then `GetMcuParam(…, 18)`), one frame per ack:
   preset names (fun 9 for each valid slot ≥ 1) → delays (fun 20) → each GAIN (fun 5) → each output's
   PEQ (fun 14) → PEAK_DRC + bypass (if present) → DELAYMODE (fun 5) → MCUGAIN, BOOSTER×3, HPF×n, LPF×n,
   NG, REMOUT, OUTMODE×n, AUXMODE, IN_MODE (if present), MIXERS (all fun 18).
5. While idle and online, send fun 2 every 1.5 s as a keep-alive.

**Edit a parameter**: send a single fun 6 (DSP) or fun 19 (MCU) frame with the whole module struct
(`Pindex = 0`). The change is live immediately.

**Store to a preset slot** (`Frm005.btn_Save_Click`): fun 10 `{PresetNo = 2…7, name}`. Slot 1 is the factory
default ("Reset" reloads slot 1).

**Recall a slot** (`Frm005.btn_Load_Click`): fun 11 `{LoadNo}`, then read everything again.

**What a preset holds.** Fun 10 sends only the slot and name, so the DSP stores its own live state: EQ, delays,
output levels and delay mode (the fun 5/6 modules). The MCU settings (HPF/LPF crossover, MCUGAIN master, BOOSTER Bass/Mid/Treble, MIXERS routing, noise
gate, remote out, out modes) are global on the device and are not part of a DSP preset. The Windows app keeps
them only in its PC tune files (`McuPreset`, `FrmMain.ts_Save_Click` / `ts_Load_Click`) and applies them with
fun 19 after loading a file. The Mac app does the same per slot: it saves crossover, master and boosts to
`~/Library/Application Support/CodiaDSP/preset-extras.json` (keyed by ProId and serial) on store, and after a
fun 11 recall it sends fun 19 for each value that differs. Presets stored from Windows or another computer have
no such copy.

**Boost step.** BOOSTER Gain is −6…+6 with step 1 in `Param.csv`, and the Windows control (`upTxt_Bass`) shows
no decimals, so the Windows app only sends whole dB. The value travels as an fp32, and the Mac app allows 0.1 dB
inside the same range. Whether the DSP honours fractions is unverified (open question 5).

**Set boot preset**: fun 8 `{LoadNo}`.

## 7. Out of scope / don't send

- Firmware update (`FirmwareUpdate.exe`, serial COM1 115200) and fun 22/23.
- UDP/Wi-Fi path (`UdpRecSend`).
- Fun 12 (delete) and fun 13 (copy) are only used by "load all presets from file"; not needed for v1.

## 8. Open questions to settle on hardware (read-only)

1. Actual input/output report size (expect 64).
2. Whether writes are acknowledged with fun 1 or echoed.
3. Whether live edits survive a power cycle without a fun-10 store.
4. Which ProId the unit reports. The owner's tune files all say 153 (C6BS); the unit itself has not been read yet.
5. Whether a fractional BOOSTER value (for example +1.5 dB) is applied as sent or rounded by the DSP.
6. The centre frequencies and shapes of the Bass/Mid/Treble boosts. Neither the Windows app nor `database.dll`
   carries them; the Mac app's EQ graph shades a 100 Hz low shelf, a 1 kHz peak and an 8 kHz high shelf and
   labels them as approximate.

## 9. Tune files (`.C6BSSet`, `.A8BSSets`, …)

`FrmMain.ts_Save_Click` writes `<unit>Set` with the settings in use; `ts_SaveAll_Click` writes `<unit>Sets` with
`Presets[0]` = in use and `Presets[1…31]` = the DSP's presets. Both are one `DevFactory` object through .NET's
`BinaryFormatter` ([MS-NRBF]), then zero padding to a power of two (the app writes its whole memory buffer).

| Object | Fields that matter |
|---|---|
| `DevFactory` | `ProId`, `DevUint` (unit name), `PresetNames[]`, `Presets[]` (`DevArchive`), `McuPreset`, `CurrentPreset`, `BootPreset` |
| `DevArchive` | `OutDelayList[]`, `OutGainList[]`, `OutPeqList[outputs, bands of Out0]` (empty where an output has fewer), `DelayMode` |
| `McuPreset` | `HpfList[]`, `LpfList[]`, `McuGainList[]`, `BoosterList[]`, `NoiseGateList[]`, `RemOutList[]`, `OutModeList[]`, `AuxMd`, `InputMode`, `Mixs` |

Each entry carries its module `Index` (the `mdindex` of §5) and the value struct of §4. `InputMode.Index` and
`Mixs.Mindex` are 0 on models without those modules. `Pindex` and `Unused*` hold leftovers from the DSP's replies
and are ignored on load.

On load the app compares `ProId` with the connected DSP, then sends delays (21), gains (6), PEQ per channel (15),
delay mode (6), and the MCU settings (19). The Mac app reads and writes the same files (`CodiaKit/WindowsTuneFile.swift`,
`NRBF.swift`), sends only what differs, and sends crossover and EQ before levels, master last.

Checked against 12 files saved by the Windows app on a C6BS (ProId 153): all load, and writing them back gives the
same bytes except `Pindex`/`Unused*` leftovers. Not checked: `…Sets` files, files from other models, and opening a
Mac-written file in the Windows app itself.
