import AppKit
import CodiaKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Mixer (input → output routing and speaker assignment)

struct MixerView: View {
    @Environment(DeviceController.self) private var c

    var body: some View {
        let m = c.model!
        VStack(spacing: 12) {
            Panel(title: "Input Mixer") {
                Hint("Each output plays the sum of the inputs ticked in its row.")
            } content: {
                Grid(alignment: .center, horizontalSpacing: 14, verticalSpacing: 8) {
                    GridRow {
                        Text("Output").gridColumnAlignment(.leading)
                        Text("")
                        if c.state.mixers != nil {
                            ForEach(0 ..< m.mixerInputCount, id: \.self) { i in
                                Text("In \(inputLetter(i))")
                                    .font(Theme.mono(11, .medium))
                                    .frame(width: 44)
                            }
                        }
                        Text("Position").gridColumnAlignment(.leading)
                        Text("Side").gridColumnAlignment(.leading)
                        Text("Speaker").gridColumnAlignment(.leading)
                    }
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.faint)
                    Rectangle().fill(Theme.border).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                    ForEach(Array(m.outputs.enumerated()), id: \.offset) { o, ch in
                        MixerRow(o: o, ch: ch, inputs: c.state.mixers == nil ? 0 : m.mixerInputCount)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity)
                .surface(Theme.field, radius: 6)
                if c.state.mixers == nil {
                    Text("This model has no input mixer; only the speaker assignment can be changed.").font(.system(size: 11)).foregroundStyle(Theme.faint)
                }
            }
            Panel(title: "Output Console") {
                Hint("Drag a fader or use ↑ ↓ in its field. Double-click for 0 dB.")
            } content: {
                GeometryReader { geo in
                    let n = CGFloat(m.outputs.count + (c.state.master == nil ? 0 : 1))
                    let w = max(84, min(130, (geo.size.width - (n - 1) * 8) / max(n, 1)))
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 0) {
                            ForEach(Array(m.outputs.enumerated()), id: \.offset) { o, ch in
                                if o > 0 { Rectangle().fill(Theme.border).frame(width: 1) }
                                ConsoleStrip(o: o, ch: ch).frame(width: w)
                            }
                            if c.state.master != nil {
                                Rectangle().fill(Theme.borderStrong).frame(width: 1)
                                MasterStrip().frame(width: w)
                            }
                        }
                        .surface(Theme.field, radius: 6)
                        .frame(minWidth: geo.size.width, minHeight: geo.size.height)
                    }
                }
                .frame(minHeight: 260)
            }
            .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, 12).padding(.bottom, 12).padding(.top, 8)
    }
}

/// One output on the console: routing summary, gain fader, mute and polarity.
struct ConsoleStrip: View {
    @Environment(DeviceController.self) private var c
    let o: Int, ch: String

    var body: some View {
        let g = c.state.gains[ch] ?? GainValue()
        let p = c.model?.param("GAIN", "Gain")
        let range = (p?.min ?? -60) ... (p?.max ?? 15)
        let mask = (c.state.mixers ?? []).indices.contains(o) ? c.state.mixers![o] : 0
        let inputs = (0 ..< (c.model?.mixerInputCount ?? 0)).filter { mask & (1 << UInt16($0)) != 0 }.map(inputLetter)
        let selected = c.selectedChannel == ch
        VStack(spacing: 8) {
            Text("CH\(channelNumber(ch))").font(.system(size: 12, weight: .semibold)).foregroundStyle(selected ? Theme.text : Theme.muted)
            Text(channelName(c, ch)).font(.system(size: 10)).foregroundStyle(Theme.faint).lineLimit(1)
            Group {
                if inputs.isEmpty && c.state.mixers != nil {
                    Text("no input").foregroundStyle(Theme.danger)
                } else {
                    Text(inputs.joined(separator: "+")).foregroundStyle(Theme.muted)
                }
            }
            .font(Theme.mono(10))
            .frame(height: 14)
            .help("Inputs routed to this output")
            VFader(value: Double(g.db), range: range, step: 0.1, highlighted: selected, dimmed: g.mute,
                   onBegin: { c.selectedChannel = ch }) { var v = g; v.db = Float($0); c.setGain(ch, v) }
                .frame(width: 44)
                .frame(maxHeight: .infinity)
            NumberField(value: Double(g.db), range: range, step: 0.1, format: "%.1f", width: 52) { var v = g; v.db = Float($0); c.setGain(ch, v) }
            HStack(spacing: 4) {
                Chip(title: "M", isOn: g.mute, onColor: Theme.danger, help: "Mute") { var v = g; v.mute.toggle(); c.setGain(ch, v) }
                Chip(title: "Ø", isOn: !g.phaseNormal, help: "Invert polarity") { var v = g; v.phaseNormal.toggle(); c.setGain(ch, v) }
            }
        }
        .padding(.vertical, 10)
        .frame(maxHeight: .infinity)
        .background(g.mute ? Theme.danger.opacity(0.13) : (selected ? Theme.raised : .clear))
        .overlay(alignment: .top) { Rectangle().fill(selected ? Theme.accent : (g.mute ? Theme.danger : .clear)).frame(height: 2) }
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { c.selectedChannel = ch })
    }
}

struct MasterStrip: View {
    @Environment(DeviceController.self) private var c

    var body: some View {
        let g = c.state.master ?? GainValue()
        let p = c.model?.param("MCUGAIN", "Gain")
        let range = (p?.min ?? -60) ... (p?.max ?? 15)
        VStack(spacing: 8) {
            Text("Master").font(.system(size: 12, weight: .semibold)).foregroundStyle(g.mute ? Theme.danger : Theme.master)
            Text("All outputs").font(.system(size: 10)).foregroundStyle(Theme.faint)
            Spacer().frame(height: 14)
            VFader(value: Double(g.db), range: range, step: 0.1, dimmed: g.mute) { var v = g; v.db = Float($0); c.setMaster(v) }
                .frame(width: 44)
                .frame(maxHeight: .infinity)
            NumberField(value: Double(g.db), range: range, step: 0.1, format: "%.1f", width: 52) { var v = g; v.db = Float($0); c.setMaster(v) }
            Chip(title: "Mute", isOn: g.mute, onColor: Theme.danger, help: "Mute every output") { var v = g; v.mute.toggle(); c.setMaster(v) }
        }
        .padding(.vertical, 10)
        .frame(maxHeight: .infinity)
        .background(g.mute ? Theme.danger.opacity(0.16) : Theme.master.opacity(0.09))
        .overlay(alignment: .top) { Rectangle().fill(g.mute ? Theme.danger : Theme.master).frame(height: 2) }
    }
}

struct MixerRow: View {
    @Environment(DeviceController.self) private var c
    let o: Int, ch: String, inputs: Int

    var body: some View {
        let masks = c.state.mixers ?? []
        let mode = c.state.outputModes[ch]
        GridRow {
            Text("CH\(channelNumber(ch))").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text)
            Text(channelName(c, ch)).font(.system(size: 12)).foregroundStyle(Theme.muted).frame(width: 90, alignment: .leading)
            ForEach(0 ..< inputs, id: \.self) { i in
                let on = o < masks.count && masks[o] & (1 << UInt16(i)) != 0
                PatchPoint(on: on) { c.setRoute(output: o, input: i, on: !on) }
                    .help("\(on ? "Disconnect" : "Connect") In \(inputLetter(i)) \(on ? "from" : "to") CH\(channelNumber(ch))")
            }
            if let m = mode {
                Picker("", selection: Binding(get: { m.site }, set: { var v = m; v.site = $0; c.setOutputMode(ch, v) })) {
                    Text("Front").tag(UInt8(0)); Text("Rear").tag(UInt8(1)); Text("Centre").tag(UInt8(2)); Text("None").tag(UInt8(3))
                }.labelsHidden().frame(width: 110)
                Picker("", selection: Binding(get: { m.side }, set: { var v = m; v.side = $0; c.setOutputMode(ch, v) })) {
                    Text("Left").tag(UInt8(1)); Text("Right").tag(UInt8(2)); Text("None").tag(UInt8(3))
                }.labelsHidden().frame(width: 100)
                Picker("", selection: Binding(get: { m.speaker }, set: { var v = m; v.speaker = $0; c.setOutputMode(ch, v) })) {
                    ForEach(OutputLabels.speaker.keys.sorted(), id: \.self) { k in Text(OutputLabels.speaker[k]!).tag(k) }
                }.labelsHidden().frame(width: 120)
            } else {
                Text("—"); Text(""); Text("")
            }
        }
    }
}

/// One routing crosspoint: a square check box. Filled = this input feeds the output.
struct PatchPoint: View {
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 4, style: .continuous).fill(on ? Theme.text : Theme.field)
                RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(on ? Theme.text : Theme.borderStrong)
                if on { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.black) }
            }
            .frame(width: 18, height: 18)
            .frame(width: 44, height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Presets & system

struct SystemView: View {
    @Environment(DeviceController.self) private var c
    @State private var storeSlot = 2
    @State private var storeName = ""

    var body: some View {
        let m = c.model!
        ScrollView {
            HStack(alignment: .top, spacing: 12) {
                Panel(title: "Presets on the DSP") {
                    VStack(alignment: .leading, spacing: 6) {
                        let p = c.state.presets
                        ForEach(1 ... 7, id: \.self) { slot in
                            let used = (p?.validMask ?? 0) & (1 << UInt32(slot)) != 0 || slot == 1
                            HStack(spacing: 8) {
                                Text("\(slot)").font(Theme.mono(12, .semibold)).foregroundStyle(Theme.muted).frame(width: 18)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(slot == 1 ? "Factory default" : (used ? (c.state.presetNames[slot] ?? "Preset \(slot)") : "Empty"))
                                        .font(.system(size: 12)).foregroundStyle(used ? Theme.text : Theme.faint)
                                    Text(slotDetail(slot, used: used)).font(.system(size: 10)).foregroundStyle(Theme.faint)
                                }
                                if p?.currentPreset == UInt32(slot) { Tag(text: "loaded") }
                                if p?.bootPreset == UInt32(slot) { Tag(text: "boot") }
                                Spacer()
                                Button("Recall") { c.recallPreset(slot: slot) }.disabled(!used)
                                Button("Set as boot") { c.setBootPreset(slot: slot) }.disabled(!used)
                            }
                            .controlSize(.small)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .surface(Theme.field, radius: 6)
                        }
                        HStack {
                            Text("Store current settings in slot")
                            Picker("", selection: $storeSlot) { ForEach(2 ... 7, id: \.self) { Text("\($0)").tag($0) } }.frame(width: 60).labelsHidden()
                            TextField("Name (up to 20 characters)", text: $storeName).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                            Button("Store") { c.storePreset(slot: storeSlot, name: storeName.isEmpty ? "Preset \(storeSlot)" : storeName) }
                        }
                        .font(.system(size: 12))
                        .padding(.top, 6)
                        Text("""
                        Slot 1 is the factory default and can't be overwritten. Slots 2–6 are banks 1–5 on the Tune page.
                        The DSP stores EQ, delays and output levels in a preset. Crossover, master, bass/mid/treble and routing are \
                        global on the device. This app keeps a copy of crossover, master and boosts for each slot on this Mac and \
                        sends it again when you recall that slot. Routing is not part of a preset. Presets stored from the Windows \
                        app or another computer have no copy.
                        """)
                        .font(.system(size: 11)).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity)

                VStack(spacing: 12) {
                    Panel(title: "Device") {
                        VStack(alignment: .leading, spacing: 4) {
                            if let i = c.state.info {
                                Text("\(m.name)").font(.system(size: 13, weight: .semibold))
                                Text("ProId \(i.proId) · firmware \(i.version) · \(i.date)").font(Theme.mono(11)).foregroundStyle(Theme.muted)
                                Text("SN \(i.serial)").font(Theme.mono(11)).foregroundStyle(Theme.muted).textSelection(.enabled)
                            }
                            Text(c.transportDescription).font(.system(size: 10)).foregroundStyle(Theme.faint).lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Panel(title: "Noise gate & remote out") {
                        VStack(alignment: .leading, spacing: 6) {
                            if let ng = c.state.noiseGate {
                                let p = m.param("NG", "Thrd", chntype: "In")
                                ValueSlider(title: "Gate", value: Double(ng.thresholdDb), range: (p?.min ?? -120) ... (p?.max ?? -60), step: 1, unit: "dB", format: "%.0f", width: 150) {
                                    var v = ng; v.thresholdDb = Float($0); c.setNoiseGate(v)
                                }
                            }
                            if let r = c.state.remoteOut {
                                ValueSlider(title: "REM on", value: Double(r.onMs), range: 0 ... 10000, step: 10, unit: "ms", format: "%.0f", width: 150) {
                                    var v = r; v.onMs = UInt16($0); c.setRemoteOut(v)
                                }
                                ValueSlider(title: "REM off", value: Double(r.offMs), range: 0 ... 10000, step: 10, unit: "ms", format: "%.0f", width: 150) {
                                    var v = r; v.offMs = UInt16($0); c.setRemoteOut(v)
                                }
                            }
                        }
                    }
                    Panel(title: "Configuration files") {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Button("Import…") { ConfigurationFiles.chooseImport(c) }
                                Button("Export…") { ConfigurationFiles.chooseExport(c) }
                            }
                            .disabled(!c.canUseFiles)
                            Text("Files are saved as .\(TuneFile.windowsExtension(m)), the Windows app's own format, so tunes can move both ways. A file holds everything on screen: EQ, crossover, delays, levels, boosts, master and speaker types.")
                                .font(.system(size: 11)).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
                            HStack {
                                Text("Automatic backups").font(.system(size: 12))
                                Spacer(minLength: 6)
                                Button("Show folder") {
                                    try? FileManager.default.createDirectory(at: DeviceSnapshot.defaultDirectory, withIntermediateDirectories: true)
                                    NSWorkspace.shared.open(DeviceSnapshot.defaultDirectory)
                                }
                            }
                            if let u = c.lastSnapshotURL { Text("Last backup: \(u.lastPathComponent)").font(Theme.mono(10)).foregroundStyle(Theme.muted).textSelection(.enabled) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(width: 400)
            }
            .padding(12)
        }
    }

    private func slotDetail(_ slot: Int, used: Bool) -> String {
        if slot == 1 { return "Read-only" }
        if !used { return (2 ... 6).contains(slot) ? "Bank \(slot - 1)" : "Spare slot" }
        let bank = (2 ... 6).contains(slot) ? "Bank \(slot - 1) · " : ""
        return bank + (c.presetExtrasSlots.contains(slot) ? "with crossover, master and boosts" : "EQ, delays and levels only")
    }
}

struct Tag: View {
    let text: String
    var body: some View {
        Text(text).font(Theme.mono(9, .medium)).foregroundStyle(Theme.muted)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(Theme.borderStrong))
    }
}

// MARK: - Log

struct LogView: View {
    @Environment(DeviceController.self) private var c
    @State private var hideKeepAlive = true

    var body: some View {
        let entries = c.log.filter { !(hideKeepAlive && $0.fun == FunCode.onlineTest.rawValue) }
        Panel(title: "Traffic Log") {
            HStack {
                Toggle("Hide keep-alive", isOn: $hideKeepAlive).toggleStyle(.checkbox)
                Button("Copy all") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(entries.map(\.line).joined(separator: "\n"), forType: .string)
                }
                Button("Clear") { c.clearLog() }
            }
            .controlSize(.small)
        } content: {
            Hint("→ sent   ← received   DRY built but not sent (writes off)   ! error")
            ScrollViewReader { proxy in
                List(entries) { e in
                    Text(e.line)
                        .font(Theme.mono(11))
                        .foregroundStyle(e.kind == .dryRun ? Theme.caution : e.kind == .error ? Theme.danger : e.kind == .received ? Theme.muted : Theme.text)
                        .textSelection(.enabled)
                        .id(e.id)
                        .listRowBackground(Color.clear)
                }
                .scrollContentBackground(.hidden)
                .surface(Theme.field, radius: 6)
                .onChange(of: entries.count) { _, _ in if let l = entries.last { proxy.scrollTo(l.id, anchor: .bottom) } }
                .onAppear { if let l = entries.last { proxy.scrollTo(l.id, anchor: .bottom) } }
            }
        }
        .padding(12)
    }
}

func inputLetter(_ i: Int) -> String { String(UnicodeScalar(UInt8(65 + i))) }
