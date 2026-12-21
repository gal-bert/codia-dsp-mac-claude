import CodiaKit
import Foundation

// Read-only hardware probe for the first test with the real DSP (handoff step 3).
// It has no write commands: CodiaDevice starts with writes disabled and this tool never enables them.

let usage = """
codia-probe — read-only checks against a Codia car DSP (USB 28E9:028A)

USAGE
  codia-probe list                 List HID interfaces from vendor 0x28E9 with report sizes (no I/O)
  codia-probe discover [--sim]     Send the discovery request and print the device info
  codia-probe read [--sim] [--out FILE.json]
                                   Read the whole live tune (read commands only) and save a JSON snapshot
OPTIONS
  --sim      Use the built-in simulated A6BS instead of USB
  --quiet    Do not print the frame log
"""

let args = Array(CommandLine.arguments.dropFirst())
let quiet = args.contains("--quiet")
let useSim = args.contains("--sim")
let outPath: String? = args.firstIndex(of: "--out").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }

let log: @Sendable (TrafficEntry) -> Void = { e in
    guard !quiet else { return }
    FileHandle.standardError.write(Data(("  " + e.line + "\n").utf8))
}

func openDevice() throws -> CodiaDevice {
    let t: ReportTransport
    if useSim {
        t = SimulatedTransport(model: ModelCatalog.shared.model(141)!)
    } else {
        let h = try HIDTransport.open()
        print("Opened: \(h.info)")
        print("Using \(h.reportSize)-byte output reports.")
        t = h
    }
    return CodiaDevice(transport: t, log: log)
}

func printInfo(_ i: DeviceInfo) {
    let m = ModelCatalog.shared.model(i.proId)
    print("""
    Device info
      ProId        \(i.proId)  →  \(m.map { "\($0.name), \($0.outputCount) outputs" } ?? "NOT IN DATABASE (writes will stay disabled)")
      Firmware     \(i.version)  (\(i.date))
      Serial       \(i.serial)
      Header       ProductID 0x\(String(format: "%02X", i.headerProductID)), DevAddr 0x\(String(format: "%02X", i.headerDevAddr))
    """)
}

func run() async -> Int32 {
    guard let cmd = args.first(where: { !$0.hasPrefix("--") && $0 != outPath }) else { print(usage); return 64 }
    do {
        switch cmd {
        case "list":
            let all = HIDTransport.list()
            if all.isEmpty { print("No HID interfaces with vendor ID 0x28E9 found. Is the DSP connected and powered?") }
            for d in all { print(d) }
            return all.isEmpty ? 1 : 0

        case "discover":
            let dev = try openDevice()
            printInfo(try await dev.discover())
            try await dev.ping()
            print("Keep-alive (fun 2) answered.")
            await dev.close()
            return 0

        case "read":
            let dev = try openDevice()
            let info = try await dev.discover()
            printInfo(info)
            let s = try await dev.readAll { done, total in
                if quiet { FileHandle.standardError.write(Data("\r  read \(done)/\(total)".utf8)) }
            }
            if quiet { FileHandle.standardError.write(Data("\n".utf8)) }
            let m = ModelCatalog.shared.model(info.proId)!
            print("Presets: boot \(s.presets?.bootPreset ?? 0), current \(s.presets?.currentPreset ?? 0), slots \(s.presets?.validSlots ?? [])")
            for (slot, name) in s.presetNames.sorted(by: { $0.key < $1.key }) { print("  slot \(slot): \(name)") }
            for ch in m.outputs {
                let g = s.gains[ch], d = s.delays[ch], h = s.hpf[ch], l = s.lpf[ch]
                let role = s.outputModes[ch].map(OutputLabels.name) ?? ""
                let padded = role.padding(toLength: 14, withPad: " ", startingAt: 0)
                print(String(format: "  %@ %@ gain %+.1f dB%@%@  delay %.2f ms  HPF %@  LPF %@  PEQ bands %d",
                             ch, padded, g?.db ?? 0, g?.mute == true ? " MUTE" : "", g?.phaseNormal == false ? " INV" : "",
                             d?.ms ?? 0, h.map { $0.bypass ? "off" : "\($0.fc) Hz" } ?? "-", l.map { $0.bypass ? "off" : "\($0.fc) Hz" } ?? "-",
                             s.peq[ch]?.count ?? 0))
            }
            if let mg = s.master { print(String(format: "  Master %+.1f dB%@", mg.db, mg.mute ? " MUTE" : "")) }
            let snap = DeviceSnapshot(proId: info.proId, modelName: m.name, note: "codia-probe read", state: s)
            let url: URL
            if let outPath { url = URL(fileURLWithPath: outPath); try snap.jsonData().write(to: url) } else { url = try snap.save() }
            print("Snapshot saved: \(url.path)")
            await dev.close()
            return 0

        default:
            print(usage); return 64
        }
    } catch {
        print("Error: \(error.localizedDescription)")
        return 1
    }
}

exit(await run())
