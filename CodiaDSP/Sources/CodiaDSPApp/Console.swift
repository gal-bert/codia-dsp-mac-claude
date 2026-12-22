import CodiaKit
import SwiftUI

@MainActor func channelNumber(_ ch: String) -> Int { (Int(ch.dropFirst(3)) ?? 0) + 1 }

@MainActor func channelName(_ c: DeviceController, _ ch: String) -> String {
    guard let m = c.state.outputModes[ch] else { return "Output \(channelNumber(ch))" }
    return OutputLabels.name(m)
}

// MARK: - Tune page

struct TuneView: View {
    var body: some View {
        GeometryReader { geo in
            // The right column grows with the window (360 pt at the minimum size, up to 480 pt).
            let right = min(max(360, geo.size.width * 0.26), 480)
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 14) {
                    ChannelStripRow()
                    EqGraphPanel().frame(maxHeight: .infinity)
                    CrossoverPanel()
                    EqBandsPanel().frame(maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity)
                VStack(spacing: 14) {
                    TimeAlignmentPanel().frame(maxHeight: .infinity)
                    PresetBanksPanel()
                }
                .frame(width: right)
            }
            .padding(.horizontal, 14).padding(.bottom, 14).padding(.top, 8)
        }
    }
}

// MARK: - Channel strips

struct ChannelStripRow: View {
    @Environment(DeviceController.self) private var c
    @State private var width: CGFloat = 0

    enum Layout { case full, short, stacked }

    /// One header layout for the whole row, so every strip has the same height: the full speaker name beside
    /// the channel number when it fits, then the short name, then the short name under the channel number.
    private func layout(_ outs: [String]) -> Layout {
        let per = width / CGFloat(max(outs.count + (c.state.master == nil ? 0 : 1), 1))
        func need(_ chars: Int) -> CGFloat { CGFloat(chars) * 7.4 + 34 + 20 + 30 }
        let modes = outs.compactMap { c.state.outputModes[$0] }
        let full = modes.map { OutputLabels.name($0).count }.max() ?? 8
        let short = modes.map { OutputLabels.shortName($0).count }.max() ?? 5
        return per >= need(full) ? .full : per >= need(short) ? .short : .stacked
    }

    var body: some View {
        let outs = c.model?.outputs ?? []
        let l = layout(outs)
        HStack(spacing: 0) {
            ForEach(Array(outs.enumerated()), id: \.offset) { i, ch in
                if i > 0 { Rectangle().fill(Theme.border).frame(width: 1) }
                ChannelStrip(ch: ch, layout: l).frame(maxWidth: .infinity)
            }
            if c.state.master != nil {
                Rectangle().fill(Theme.borderStrong).frame(width: 1)
                MasterStripTop(stacked: l == .stacked).frame(maxWidth: .infinity)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(Theme.border))
    }
}

struct ChannelStrip: View {
    @Environment(DeviceController.self) private var c
    let ch: String
    var layout: ChannelStripRow.Layout = .full

    var body: some View {
        let g = c.state.gains[ch] ?? GainValue()
        let selected = c.selectedChannel == ch
        let p = c.model?.param("GAIN", "Gain")
        let range = (p?.min ?? -60) ... (p?.max ?? 15)

        VStack(alignment: .leading, spacing: 8) {
            // Full speaker name when it fits, the short form ("FL TW") in narrow strips.
            switch layout {
            case .full: header(.full)
            case .short: header(.short)
            case .stacked:
                VStack(alignment: .leading, spacing: 2) {      // narrowest: name under the channel number
                    channelLabel
                    SpeakerMenu(ch: ch, mode: c.state.outputModes[ch], style: .short)
                }
            }
            HStack(spacing: 6) {
                Slider(value: Binding(get: { Double(g.db) }, set: { var v = g; v.db = Float(($0 * 10).rounded() / 10); c.setGain(ch, v) }), in: range)
                    .controlSize(.mini).tint(Theme.muted)
                NumberField(value: Double(g.db), range: range, step: 0.1, format: "%.1f", width: 50, fontSize: 12) {
                    var v = g; v.db = Float($0); c.setGain(ch, v)
                }
                .opacity(g.mute ? 0.5 : 1)
            }
            HStack(spacing: 4) {
                Chip(title: "M", isOn: g.mute, onColor: Theme.danger, help: "Mute this output") { var v = g; v.mute.toggle(); c.setGain(ch, v) }
                Chip(title: "Ø", isOn: !g.phaseNormal, help: "Invert polarity") { var v = g; v.phaseNormal.toggle(); c.setGain(ch, v) }
                Spacer(minLength: 0)
                Text(g.mute ? "muted" : "dB").font(Theme.mono(10)).lineLimit(1).fixedSize().foregroundStyle(g.mute ? Theme.danger : Theme.faint)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(g.mute ? Theme.danger.opacity(selected ? 0.20 : 0.13) : (selected ? Theme.raised : Color.clear))
        .overlay(alignment: .top) { Rectangle().fill(selected ? Theme.accent : (g.mute ? Theme.danger : .clear)).frame(height: 2) }
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { select() })
    }

    private var channelLabel: some View {
        Text("CH\(channelNumber(ch))")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(c.selectedChannel == ch ? Theme.text : Theme.muted)
            .fixedSize()
    }

    private func header(_ style: SpeakerMenu.Style) -> some View {
        HStack(spacing: 4) {
            channelLabel
            Spacer(minLength: 2)
            SpeakerMenu(ch: ch, mode: c.state.outputModes[ch], style: style)
        }
    }

    private func select() {
        guard c.selectedChannel != ch else { return }
        c.selectedChannel = ch
        if c.selectedBand >= (c.state.peq[ch]?.count ?? 0) { c.selectedBand = 0 }
    }
}

/// Speaker position / side / type for one output.
struct SpeakerMenu: View {
    @Environment(DeviceController.self) private var c
    let ch: String
    let mode: OutputModeValue?
    enum Style { case full, short }
    var style: Style = .full

    var body: some View {
        if let o = mode {
            Menu {
                Picker("Position", selection: Binding(get: { o.site }, set: { var v = o; v.site = $0; c.setOutputMode(ch, v) })) {
                    Text("Front").tag(UInt8(0)); Text("Rear").tag(UInt8(1)); Text("Centre").tag(UInt8(2)); Text("None").tag(UInt8(3))
                }.pickerStyle(.menu)
                Picker("Side", selection: Binding(get: { o.side }, set: { var v = o; v.side = $0; c.setOutputMode(ch, v) })) {
                    Text("Left").tag(UInt8(1)); Text("Right").tag(UInt8(2)); Text("None").tag(UInt8(3))
                }.pickerStyle(.menu)
                Picker("Speaker", selection: Binding(get: { o.speaker }, set: { var v = o; v.speaker = $0; c.setOutputMode(ch, v) })) {
                    ForEach(OutputLabels.speaker.keys.sorted(), id: \.self) { k in Text(OutputLabels.speaker[k]!).tag(k) }
                }.pickerStyle(.menu)
            } label: {
                switch style {
                case .full: Text(OutputLabels.name(o)).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
                case .short: Text(OutputLabels.shortName(o)).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .fixedSize()
            .help("\(OutputLabels.name(o)): speaker position and type")
        }
    }
}

// MARK: - EQ graph

struct EqGraphPanel: View {
    @Environment(DeviceController.self) private var c
    /// Outputs drawn as thin outlines behind the selected one.
    @State private var compare: Set<String> = []

    var body: some View {
        let ch = c.selectedChannel
        let outs = c.model?.outputs ?? []
        let p = c.model?.param("PEQ", "Gain")
        let names = c.model?.crossoverTypeNames ?? []
        let overlays: [EqGraph.Overlay] = outs.enumerated().compactMap { i, o in
            guard o != ch, compare.contains(o) else { return nil }
            return EqGraph.Overlay(label: "CH\(i + 1)", color: Theme.channel(i), bands: c.state.peq[o] ?? [], hpf: c.state.hpf[o], lpf: c.state.lpf[o])
        }
        Panel(title: "CH\(channelNumber(ch)) · \(channelName(c, ch))") {
            Hint("Drag a point, or an HPF / LPF tab or line")
            Spacer(minLength: 10)
            CompareChips(outs: outs, current: ch, compare: $compare).fixedSize()
            Button("Flatten") { c.flattenEq(ch) }
                .buttonStyle(.bordered).controlSize(.small)
                .help("Set every band of this output to 0 dB")
        } content: {
            EqGraph(bands: c.state.peq[ch] ?? [], hpf: c.state.hpf[ch], lpf: c.state.lpf[ch], typeNames: names,
                    gainRange: (p?.min ?? -6) ... (p?.max ?? 6), boosters: c.state.boosters, overlays: overlays,
                    selected: Binding(get: { c.selectedBand }, set: { c.selectedBand = $0 }),
                    onBandChange: { i, b in c.setPeqBand(ch, i, b) },
                    onCrossoverChange: { high, v in c.setCrossover(ch, high: high, v) })
                .frame(minHeight: 120)
                .surface(Theme.field, radius: 6)
            GraphKey(boosts: !c.state.boosters.isEmpty)
            if !overlays.isEmpty {
                CompareLegend(outs: outs, current: ch, compare: compare, typeNames: names)
            }
        }
        .onChange(of: c.model?.proId) { _, _ in compare = [] }
    }
}

/// What the colours on the EQ graph mean.
struct GraphKey: View {
    let boosts: Bool

    var body: some View {
        HStack(spacing: 16) {
            item(Theme.text, "This output", line: true)
            item(Theme.accent, "Selected band")
            item(Theme.danger, "Band off")
            item(Theme.hpf, "High-pass cut")
            item(Theme.lpf, "Low-pass cut")
            if boosts { item(Theme.boost, "Bass / mid / treble boost (all outputs, approx.)") }
            Spacer(minLength: 0)
        }
        .font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1)
    }

    private func item(_ color: Color, _ text: String, line: Bool = false) -> some View {
        HStack(spacing: 6) {
            if line { Rectangle().fill(color).frame(width: 14, height: 2) }
            else { RoundedRectangle(cornerRadius: 2).fill(color.opacity(0.55)).frame(width: 10, height: 10) }
            Text(text)
        }
    }
}

/// "Compare 1 2 3 …": toggles other outputs on the graph. The selected output's chip is the white one.
struct CompareChips: View {
    @Environment(DeviceController.self) private var c
    let outs: [String]
    let current: String
    @Binding var compare: Set<String>

    var body: some View {
        HStack(spacing: 4) {
            Text("Compare").font(.system(size: 12)).foregroundStyle(Theme.muted).fixedSize()
            ForEach(Array(outs.enumerated()), id: \.offset) { i, o in
                let isCur = o == current, on = compare.contains(o) && !isCur
                Button {
                    if isCur { return }
                    if on { compare.remove(o) } else { compare.insert(o) }
                } label: {
                    Text("\(i + 1)")
                        .font(Theme.mono(11, .semibold))
                        .foregroundStyle(isCur ? Color.black : (on ? Color.black : Theme.channel(i)))
                        .frame(width: 22, height: 22)
                        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(isCur ? Theme.text : (on ? Theme.channel(i) : Theme.field)))
                        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(isCur ? Color.clear : Theme.channel(i).opacity(on ? 0 : 0.55)))
                }
                .buttonStyle(.plain)
                .help(isCur ? "CH\(i + 1) is the output you are editing" : "\(on ? "Hide" : "Show") CH\(i + 1) · \(channelName(c, o)) on the graph")
            }
            let others = outs.filter { $0 != current }
            Button(others.allSatisfy(compare.contains) ? "None" : "All") {
                if others.allSatisfy(compare.contains) { compare = [] } else { compare = Set(others) }
            }
            .buttonStyle(.bordered).controlSize(.small)
            .help("Show or hide every other output")
        }
    }
}

/// One line per compared output, with its crossover so the points can be read off.
struct CompareLegend: View {
    @Environment(DeviceController.self) private var c
    let outs: [String]
    let current: String
    let compare: Set<String>
    let typeNames: [String]

    private func filter(_ v: CrossoverValue?, _ tag: String) -> String {
        guard let v else { return "\(tag) –" }
        if v.bypass { return "\(tag) off" }
        let t = typeNames.indices.contains(Int(v.type)) ? " " + FilterResponse.label(typeNames[Int(v.type)]) : ""
        return "\(tag) \(compactHz(Double(v.fc))) Hz\(t)"
    }

    var body: some View {
        let shown = outs.enumerated().filter { $0.element == current || compare.contains($0.element) }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 330), spacing: 16, alignment: .leading)], alignment: .leading, spacing: 4) {
            ForEach(shown, id: \.offset) { i, o in
                let isCur = o == current
                HStack(spacing: 8) {
                    Rectangle().fill(isCur ? Theme.text : Theme.channel(i)).frame(width: 14, height: isCur ? 2 : 2)
                    Text("CH\(i + 1)").font(Theme.mono(11, .semibold)).foregroundStyle(isCur ? Theme.text : Theme.channel(i))
                    Text(channelName(c, o)).font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1)
                    Text(filter(c.state.hpf[o], "HPF") + " · " + filter(c.state.lpf[o], "LPF"))
                        .font(Theme.mono(11)).foregroundStyle(Theme.faint).lineLimit(1)
                }
                .contentShape(Rectangle())
                .onTapGesture { c.selectedChannel = o }
                .help(isCur ? "The output you are editing" : "Click to edit CH\(i + 1)")
            }
        }
    }
}

struct EqGraph: View {
    let bands: [PeqBand]
    let hpf: CrossoverValue?, lpf: CrossoverValue?
    let typeNames: [String]
    let gainRange: ClosedRange<Double>
    var boosters: [String: Float] = [:]
    var overlays: [Overlay] = []
    @Binding var selected: Int
    let onBandChange: (Int, PeqBand) -> Void
    var onCrossoverChange: (Bool, CrossoverValue) -> Void = { _, _ in }

    /// Another output's full response (EQ and crossover), drawn behind the selected one.
    struct Overlay {
        let label: String
        let color: Color
        let bands: [PeqBand]
        let hpf: CrossoverValue?, lpf: CrossoverValue?
    }

    /// What the pointer is on. A band point, or a crossover edge (its tab or its line).
    private enum Target: Equatable { case band(Int), crossover(high: Bool) }

    /// A press in progress, with the value it started from. `target` is nil when the press began on empty graph,
    /// so sweeping across a point does not pick it up.
    private struct Press { let target: Target?; let band: PeqBand?; let crossover: CrossoverValue?; var moved = false }

    @State private var press: Press?
    @State private var hover: Target?

    private var dbHi: Double { max(12, gainRange.upperBound) }
    private var dbLo: Double { -18 }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let plot = CGRect(x: 40, y: 32, width: max(size.width - 54, 1), height: max(size.height - 56, 1))
            let x = { (f: Double) -> CGFloat in plot.minX + CGFloat(log10(f / 20) / 3) * plot.width }
            let y = { (db: Double) -> CGFloat in plot.minY + CGFloat((dbHi - min(max(db, dbLo), dbHi)) / (dbHi - dbLo)) * plot.height }
            ZStack {
                Canvas { ctx, _ in draw(ctx, plot: plot, x: x, y: y) }
                ForEach(Array(bands.enumerated()), id: \.offset) { i, b in
                    handle(i, b, at: CGPoint(x: x(Double(b.fc)), y: y(Double(b.gainDb))))
                }
                if let h = hpf { crossoverTab(h, high: true, plot: plot) }
                if let l = lpf { crossoverTab(l, high: false, plot: plot) }
            }
            // One gesture for the whole graph, which finds what is under the pointer itself. Points and tabs are placed
            // with .position, so each fills the graph; separate gestures on those stacked layers did not get the mouse.
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in drag(g, plot: plot) }
                    .onEnded { g in drag(g, plot: plot); press = nil }
            )
            .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { g in
                guard case .band(let i)? = target(at: g.location, plot: plot), bands[i].gainDb != 0 else { return }
                var v = bands[i]; v.gainDb = 0; onBandChange(i, v)
            })
            .onContinuousHover { phase in
                switch phase {
                case .active(let p):
                    let t = target(at: p, plot: plot)
                    if t != hover { hover = t }
                    switch t {
                    case .crossover: NSCursor.resizeLeftRight.set()
                    case .band: NSCursor.openHand.set()
                    case nil: NSCursor.arrow.set()
                    }
                case .ended: hover = nil; NSCursor.arrow.set()
                }
            }
            .help(tip)
        }
    }

    // MARK: Pointer

    private func xPos(_ f: Double, _ plot: CGRect) -> CGFloat {
        min(max(plot.minX + CGFloat(log10(max(f, 1) / 20) / 3) * plot.width, plot.minX), plot.maxX)
    }

    private func yPos(_ db: Double, _ plot: CGRect) -> CGFloat {
        plot.minY + CGFloat((dbHi - min(max(db, dbLo), dbHi)) / (dbHi - dbLo)) * plot.height
    }

    private func tabText(_ v: CrossoverValue, high: Bool) -> String {
        "\(high ? "HPF" : "LPF") \(compactHz(Double(v.fc)))\(v.bypass ? " off" : "")"
    }

    /// Where a crossover tab sits: HPF to the right of its line, LPF to the left, in the strip above the plot.
    private func tabRect(_ v: CrossoverValue, high: Bool, _ plot: CGRect) -> CGRect {
        let w = CGFloat(tabText(v, high: high).count) * 7.2 + 16
        let px = xPos(Double(v.fc), plot)
        let left = high ? min(px, plot.maxX - w) : max(px - w, plot.minX)
        return CGRect(x: left, y: plot.minY - 27, width: w, height: 22)
    }

    /// The tab under the pointer, else the nearest point within 18 pt, else a crossover line within 6 pt.
    private func target(at p: CGPoint, plot: CGRect) -> Target? {
        let edges = [(true, hpf), (false, lpf)].compactMap { high, v in v.map { (high: high, value: $0) } }
        if let e = edges.filter({ tabRect($0.value, high: $0.high, plot).insetBy(dx: -4, dy: -4).contains(p) })
            .min(by: { abs(tabRect($0.value, high: $0.high, plot).midX - p.x) < abs(tabRect($1.value, high: $1.high, plot).midX - p.x) }) {
            return .crossover(high: e.high)
        }
        var best: (i: Int, d: CGFloat)?
        for (i, b) in bands.enumerated() {
            var d = hypot(xPos(Double(b.fc), plot) - p.x, yPos(Double(b.gainDb), plot) - p.y)
            guard d <= 18 else { continue }
            if i == selected { d -= 3 }      // of two overlapping points, prefer the selected one
            if best == nil || d < best!.d { best = (i, d) }
        }
        if let best { return .band(best.i) }
        guard p.y >= plot.minY - 6, p.y <= plot.maxY else { return nil }
        if let e = edges.map({ (high: $0.high, d: abs(xPos(Double($0.value.fc), plot) - p.x)) }).filter({ $0.d <= 6 }).min(by: { $0.d < $1.d }) {
            return .crossover(high: e.high)
        }
        return nil
    }

    private func drag(_ g: DragGesture.Value, plot: CGRect) {
        if press == nil {
            let t = target(at: g.startLocation, plot: plot)
            switch t {
            case .band(let i)?: selected = i; press = Press(target: t, band: bands[i], crossover: nil)
            case .crossover(let high)?: press = Press(target: t, band: nil, crossover: high ? hpf : lpf)
            case nil: press = Press(target: nil, band: nil, crossover: nil)
            }
        }
        guard var p = press else { return }
        // A plain click selects without changing any value.
        if !p.moved {
            guard hypot(g.translation.width, g.translation.height) >= 2 else { return }
            p.moved = true; press = p
        }
        if case .band(let i)? = p.target, let start = p.band { move(i, from: start, by: g.translation, plot: plot) }
        if case .crossover(let high)? = p.target, let start = p.crossover { dragCrossover(high: high, from: start, dx: g.translation.width, plot: plot) }
    }

    private var tip: String {
        switch hover {
        case .band(let i)? where bands.indices.contains(i):
            let b = bands[i]
            return "Band \(i + 1)\(b.bypass ? " (off)" : ""): \(compactHz(Double(b.fc))) Hz, \(String(format: "%+.1f", b.gainDb)) dB, Q \(String(format: "%.2f", b.q)). Double-click for 0 dB."
        case .crossover(let high)?:
            let off = (high ? hpf : lpf)?.bypass == true
            return "Drag to change the \(high ? "high" : "low")-pass frequency\(off ? " (the filter is off; turn it on below)" : "")"
        default: return ""
        }
    }

    @ViewBuilder
    private func handle(_ i: Int, _ b: PeqBand, at pt: CGPoint) -> some View {
        let isSel = i == selected
        let hot = hover == .band(i)
        let d: CGFloat = isSel ? 18 : (hot ? 16 : 12)
        Circle()
            .fill(isSel ? (b.bypass ? Theme.danger : Theme.accent) : (b.bypass ? Theme.danger.opacity(0.25) : Theme.field))
            .overlay(Circle().strokeBorder(b.bypass ? Theme.danger : (isSel ? Color.white : Theme.text), style: StrokeStyle(lineWidth: hot ? 2 : 1.5, dash: b.bypass && !isSel ? [2, 2] : [])))
            .overlay { if isSel { Text("\(i + 1)").font(Theme.mono(9, .bold)).foregroundStyle(.black) } }
            .frame(width: d, height: d)
            .accessibilityLabel("Band \(i + 1), \(compactHz(Double(b.fc))) Hz, \(String(format: "%+.1f", b.gainDb)) dB")
            .position(pt)
            .zIndex(isSel ? 1 : 0)
            .allowsHitTesting(false)
    }

    /// The tab on a crossover edge. Dragging is handled by the graph's own gesture.
    @ViewBuilder
    private func crossoverTab(_ v: CrossoverValue, high: Bool, plot: CGRect) -> some View {
        let color = high ? Theme.hpf : Theme.lpf
        let r = tabRect(v, high: high, plot)
        let hot = hover == .crossover(high: high)
        let fill: Color = v.bypass ? Theme.field : color
        let edge: Color = hot ? Color.white : (v.bypass ? color.opacity(0.6) : Color.clear)
        let dash: [CGFloat] = v.bypass ? [3, 2] : []
        Text(tabText(v, high: high))
            .font(Theme.mono(11, .semibold))
            .foregroundStyle(v.bypass ? color : Color.black)
            .lineLimit(1).fixedSize()
            .frame(width: r.width, height: r.height)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(edge, style: StrokeStyle(lineWidth: 1, dash: dash)))
            .position(x: r.midX, y: r.midY)
            .zIndex(2)
            .allowsHitTesting(false)
    }

    private func dragCrossover(high: Bool, from s: CrossoverValue, dx: CGFloat, plot: CGRect) {
        let t = log10(Double(s.fc) / 20) / 3 + Double(dx / plot.width)
        let f = min(max(20 * pow(1000, t), 20), 20000)
        // Round to a sensible step for the range: 1 Hz below 200, 5 Hz below 2k, 50 Hz above.
        let step: Double = f < 200 ? 1 : (f < 2000 ? 5 : 50)
        var n = s; n.fc = UInt32((f / step).rounded() * step)
        if n != (high ? hpf : lpf) { onCrossoverChange(high, n) }
    }

    private func move(_ i: Int, from s: PeqBand, by t: CGSize, plot: CGRect) {
        guard bands.indices.contains(i) else { return }
        let nx = min(max(xPos(Double(s.fc), plot) + t.width, plot.minX), plot.maxX)
        let f = 20 * pow(1000, Double((nx - plot.minX) / plot.width))
        let dg = -Double(t.height / plot.height) * (dbHi - dbLo)
        var v = s
        v.fc = UInt32(f.rounded())
        v.gainDb = Float((min(max(Double(s.gainDb) + dg, gainRange.lowerBound), gainRange.upperBound) * 10).rounded() / 10)
        if v != bands[i] { onBandChange(i, v) }
    }

    private func draw(_ ctx: GraphicsContext, plot: CGRect, x: (Double) -> CGFloat, y: (Double) -> CGFloat) {
        var minor = Path()
        for f in [30.0, 40, 50, 60, 70, 80, 90, 200, 300, 400, 500, 600, 700, 800, 900, 2000, 3000, 4000, 5000, 6000, 7000, 8000, 9000] {
            minor.move(to: CGPoint(x: x(f), y: plot.minY)); minor.addLine(to: CGPoint(x: x(f), y: plot.maxY))
        }
        ctx.stroke(minor, with: .color(Theme.grid.opacity(0.6)), lineWidth: 1)
        var major = Path()
        for db in stride(from: dbLo, through: dbHi, by: 6) { major.move(to: CGPoint(x: plot.minX, y: y(db))); major.addLine(to: CGPoint(x: plot.maxX, y: y(db))) }
        for f in [20.0, 100, 1000, 10000, 20000] { major.move(to: CGPoint(x: x(f), y: plot.minY)); major.addLine(to: CGPoint(x: x(f), y: plot.maxY)) }
        ctx.stroke(major, with: .color(Theme.grid), lineWidth: 1)
        ctx.stroke(Path { p in p.move(to: CGPoint(x: plot.minX, y: y(0))); p.addLine(to: CGPoint(x: plot.maxX, y: y(0))) },
                   with: .color(Theme.borderStrong), lineWidth: 1)
        for (f, t) in [(20.0, "20"), (50, "50"), (100, "100"), (200, "200"), (500, "500"), (1000, "1k"), (2000, "2k"), (5000, "5k"), (10000, "10k"), (20000, "20k")] {
            ctx.draw(Text(t).font(Theme.mono(11)).foregroundStyle(Theme.muted), at: CGPoint(x: x(f), y: plot.maxY + 12))
        }
        for db in stride(from: dbLo, through: dbHi, by: 6) {
            ctx.draw(Text(db > 0 ? "+\(Int(db))" : "\(Int(db))").font(Theme.mono(11)).foregroundStyle(Theme.muted),
                     at: CGPoint(x: plot.minX - 7, y: y(db)), anchor: .trailing)
        }

        let freqs = FilterResponse.logFrequencies(count: 320)

        if let h = hpf {
            if !h.bypass { ctx.fill(Path(CGRect(x: plot.minX, y: plot.minY, width: x(Double(h.fc)) - plot.minX, height: plot.height)), with: .color(Theme.hpf.opacity(0.08))) }
            marker(ctx, at: x(Double(h.fc)), plot: plot, color: Theme.hpf, off: h.bypass)
        }
        if let l = lpf {
            if !l.bypass { ctx.fill(Path(CGRect(x: x(Double(l.fc)), y: plot.minY, width: plot.maxX - x(Double(l.fc)), height: plot.height)), with: .color(Theme.lpf.opacity(0.08))) }
            marker(ctx, at: x(Double(l.fc)), plot: plot, color: Theme.lpf, off: l.bypass)
        }

        for o in overlays {
            let oy = FilterResponse.channelDb(bands: o.bands, hpf: o.hpf, lpf: o.lpf, typeNames: typeNames, frequencies: freqs)
            var path = Path()
            for (i, f) in freqs.enumerated() {
                let pt = CGPoint(x: x(f), y: y(oy[i]))
                if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
            }
            ctx.stroke(path, with: .color(o.color.opacity(0.9)), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            // label the curve where it is highest, so each line can be told apart without the legend
            if let k = oy.indices.max(by: { oy[$0] < oy[$1] }) {
                let lx = min(max(x(freqs[k]), plot.minX + 20), plot.maxX - 20)
                ctx.draw(Text(o.label).font(Theme.mono(10, .semibold)).foregroundStyle(o.color),
                         at: CGPoint(x: lx, y: max(y(oy[k]) - 9, plot.minY + 8)))
            }
        }

        let ys = FilterResponse.channelDb(bands: bands, hpf: hpf, lpf: lpf, typeNames: typeNames, frequencies: freqs)
        drawBoosts(ctx, plot: plot, x: x, y: y, freqs: freqs, base: ys)

        if bands.indices.contains(selected), !bands[selected].bypass {
            let b = bands[selected]
            var area = Path()
            area.move(to: CGPoint(x: plot.minX, y: y(0)))
            for f in freqs { area.addLine(to: CGPoint(x: x(f), y: y(FilterResponse.peakingDb(b, at: f)))) }
            area.addLine(to: CGPoint(x: plot.maxX, y: y(0)))
            area.closeSubpath()
            ctx.fill(area, with: .color(Theme.accent.opacity(0.14)))
        }

        var curve = Path()
        for (i, f) in freqs.enumerated() {
            let pt = CGPoint(x: x(f), y: y(ys[i]))
            if i == 0 { curve.move(to: pt) } else { curve.addLine(to: pt) }
        }
        ctx.stroke(curve, with: .color(Theme.text), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))

        if bands.indices.contains(selected) {
            let b = bands[selected]
            let s = "\(compactHz(Double(b.fc))) Hz  \(String(format: "%+.1f", b.gainDb)) dB  Q \(String(format: "%.2f", b.q))\(b.bypass ? "  off" : "")"
            ctx.draw(Text("Band \(selected + 1)  ").font(Theme.mono(12)).foregroundStyle(Theme.muted) + Text(s).font(Theme.mono(12)).foregroundStyle(Theme.text),
                     at: CGPoint(x: plot.maxX - 8, y: plot.minY + 11), anchor: .trailing)
        }
    }

    /// Bass / Mid / Treble boost: a "shadow" from this output's curve to the curve with the boost added
    /// (boosts act on every output), plus each boost's span along the bottom. Shapes are approximate.
    private func drawBoosts(_ ctx: GraphicsContext, plot: CGRect, x: (Double) -> CGFloat, y: (Double) -> CGFloat, freqs: [Double], base: [Double]) {
        let present = ToneControl.allCases.filter { boosters[$0.rawValue] != nil }
        guard !present.isEmpty else { return }
        for t in present {
            let g = Double(boosters[t.rawValue] ?? 0)
            let lo = x(t.span.lowerBound), hi = x(t.span.upperBound), by = plot.maxY - 6
            ctx.stroke(Path { p in
                p.move(to: CGPoint(x: lo + 2, y: by - 3)); p.addLine(to: CGPoint(x: lo + 2, y: by))
                p.addLine(to: CGPoint(x: hi - 2, y: by)); p.addLine(to: CGPoint(x: hi - 2, y: by - 3))
            }, with: .color(g == 0 ? Theme.border : Theme.boost.opacity(0.7)), lineWidth: 1)
            ctx.draw(Text("\(t.rawValue) \(String(format: "%+.1f", g))").font(Theme.mono(10)).foregroundStyle(g == 0 ? Theme.faint : Theme.boost),
                     at: CGPoint(x: x(t.nominalHz), y: by - 9))
            guard g != 0 else { continue }
            var top: [CGPoint] = [], bottom: [CGPoint] = []
            var edge = Path(), drawing = false
            for (i, f) in freqs.enumerated() {
                let d = t.db(gain: g, at: f)
                let pt = CGPoint(x: x(f), y: y(base[i] + d))
                top.append(pt); bottom.append(CGPoint(x: x(f), y: y(base[i])))
                if abs(d) > 0.15 { if drawing { edge.addLine(to: pt) } else { edge.move(to: pt); drawing = true } } else { drawing = false }
            }
            var area = Path()
            area.move(to: top[0])
            for pt in top.dropFirst() { area.addLine(to: pt) }
            for pt in bottom.reversed() { area.addLine(to: pt) }
            area.closeSubpath()
            ctx.fill(area, with: .color(Theme.boost.opacity(0.22)))
            ctx.stroke(edge, with: .color(Theme.boost.opacity(0.9)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }
    }

    private func marker(_ ctx: GraphicsContext, at px: CGFloat, plot: CGRect, color: Color, off: Bool) {
        ctx.stroke(Path { p in p.move(to: CGPoint(x: px, y: plot.minY - 5)); p.addLine(to: CGPoint(x: px, y: plot.maxY)) },
                   with: .color(color.opacity(off ? 0.4 : 0.9)), style: StrokeStyle(lineWidth: off ? 1 : 1.5, dash: [3, 3]))
    }
}

// MARK: - Crossover & Sound FX

/// Crossover settings for the selected output (on/off, frequency, family and slope; the frequencies can also be
/// dragged on the EQ graph) and the Sound FX tone controls, which act on every output.
struct CrossoverPanel: View {
    @Environment(DeviceController.self) private var c

    var body: some View {
        let ch = c.selectedChannel
        let fx = ["Bass", "Mid", "Treble"].filter { c.state.boosters[$0] != nil }
        Panel(title: fx.isEmpty ? "Crossover" : "Crossover & Sound FX") {
            Hint("Drag HPF / LPF on the graph above, or set them here")
        } content: {
            HStack(alignment: .top, spacing: 0) {
                CrossoverGrid(ch: ch)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !fx.isEmpty {
                    Rectangle().fill(Theme.border).frame(width: 1).padding(.horizontal, 18)
                    SoundFxGroup(names: fx)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Section heading used by both halves of the Crossover & Sound FX panel.
struct SectionHeading<Trailing: View>: View {
    let title: String, detail: String
    var color: Color = Theme.text
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(color)
            Text(detail).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
            Spacer(minLength: 8)
            trailing
        }
        .frame(height: 22)
    }
}

/// High-pass and low-pass, one row each: on/off, name, frequency, family, slope.
struct CrossoverGrid: View {
    @Environment(DeviceController.self) private var c
    let ch: String

    private struct Option: Hashable { let index: Int; let family: FilterResponse.Family; let order: Int }

    private static func familyName(_ f: FilterResponse.Family) -> String {
        switch f { case .butterworth: return "Butterworth"; case .bessel: return "Bessel"; case .linkwitz: return "Linkwitz-Riley" }
    }

    var body: some View {
        let options = (c.model?.crossoverTypeNames ?? []).enumerated().compactMap { i, n in
            FilterResponse.parseType(n).map { Option(index: i, family: $0.0, order: $0.1) }
        }
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading(title: "Crossover", detail: "CH\(channelNumber(ch)) · \(channelName(c, ch))") { EmptyView() }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 12) {
                row(high: true, options: options)
                row(high: false, options: options)
            }
        }
    }

    @ViewBuilder
    private func row(high: Bool, options: [Option]) -> some View {
        let value = high ? c.state.hpf[ch] : c.state.lpf[ch]
        let color = high ? Theme.hpf : Theme.lpf
        let title = high ? "High-pass" : "Low-pass"
        if let x = value {
            let current = options.first { $0.index == Int(x.type) }
            let families = options.reduce(into: [FilterResponse.Family]()) { if !$0.contains($1.family) { $0.append($1.family) } }
            GridRow {
                Toggle(isOn: Binding(get: { !x.bypass }, set: { var v = x; v.bypass = !$0; c.setCrossover(ch, high: high, v) })) { EmptyView() }
                    .toggleStyle(.switch).controlSize(.small).labelsHidden().tint(color)
                    .help("Turn the \(title.lowercased()) filter on or off")
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(x.bypass ? Theme.muted : color)
                    .fixedSize()
                    .help(x.bypass ? "\(title) is off: nothing is cut" : "Cuts \(high ? "below" : "above") \(compactHz(Double(x.fc))) Hz")
                HStack(spacing: 4) {
                    NumberField(value: Double(x.fc), range: 20 ... 22000, step: 1, format: "%.0f", width: 66, fontSize: 13, height: 24) {
                        var v = x; v.fc = UInt32($0); c.setCrossover(ch, high: high, v)
                    }
                    Text("Hz").font(Theme.mono(11)).foregroundStyle(Theme.faint)
                }
                .fixedSize()
                Picker("Family", selection: Binding(
                    get: { current?.family ?? .butterworth },
                    set: { fam in
                        let want = current?.order ?? 2
                        if let o = options.filter({ $0.family == fam }).min(by: { abs($0.order - want) < abs($1.order - want) }) {
                            var v = x; v.type = UInt8(o.index); c.setCrossover(ch, high: high, v)
                        }
                    })) {
                    ForEach(families, id: \.self) { Text(Self.familyName($0)).tag($0) }
                }
                .labelsHidden().controlSize(.small).frame(minWidth: 84, maxWidth: .infinity)
                .help("Filter family")
                .opacity(x.bypass ? 0.5 : 1)
                Picker("Slope", selection: Binding(
                    get: { current?.order ?? 2 },
                    set: { order in
                        if let o = options.first(where: { $0.family == current?.family && $0.order == order }) {
                            var v = x; v.type = UInt8(o.index); c.setCrossover(ch, high: high, v)
                        }
                    })) {
                    ForEach(options.filter { $0.family == current?.family }.map(\.order), id: \.self) { Text("\($0 * 6) dB/oct").tag($0) }
                }
                .labelsHidden().controlSize(.small).frame(minWidth: 80, maxWidth: 160)
                .help("Slope: how steeply it cuts")
                .opacity(x.bypass ? 0.5 : 1)
            }
        } else {
            GridRow {
                Color.clear.frame(width: 1, height: 1)
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                Text("not available on this output").font(.system(size: 12)).foregroundStyle(Theme.faint)
                    .gridCellColumns(3)
            }
        }
    }
}

/// Bass / Mid / Treble boost. Global on the device: one setting for every output.
struct SoundFxGroup: View {
    @Environment(DeviceController.self) private var c
    let names: [String]

    var body: some View {
        let bp = c.model?.param("BOOSTER", "Gain")
        let range = (bp?.min ?? -6) ... (bp?.max ?? 6)
        let caption = ["Bass": "~100 Hz", "Mid": "~1 kHz", "Treble": "~8 kHz"]
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading(title: "Sound FX", detail: "all outputs", color: Theme.boost) {
                Button("Reset") { for n in names where c.state.boosters[n] != 0 { c.setBooster(n, 0) } }
                    .buttonStyle(.bordered).controlSize(.small)
                    .disabled(names.allSatisfy { c.state.boosters[$0] == 0 })
                    .help("Set bass, mid and treble back to 0 dB")
            }
            HStack(alignment: .center, spacing: 0) {
                ForEach(Array(names.enumerated()), id: \.offset) { i, n in
                    if i > 0 { Spacer(minLength: 10) }
                    Knob(title: n, value: Double(c.state.boosters[n] ?? 0), range: range, step: 0.1, size: 50, caption: caption[n] ?? "",
                         tint: Theme.boost, horizontal: true) {
                        c.setBooster(n, Float($0))
                    }
                }
            }
        }
    }
}

// MARK: - EQ fader bank

/// One column per band. Columns widen to fill the panel (46–90 pt) and scroll sideways when the bands don't fit.
struct EqBandsPanel: View {
    @Environment(DeviceController.self) private var c

    static let gap: CGFloat = 4

    var body: some View {
        let ch = c.selectedChannel
        let bands = c.state.peq[ch] ?? []
        let m = c.model
        let gp = m?.param("PEQ", "Gain"), qp = m?.param("PEQ", "Q")
        let gainLimits = (gp?.min ?? -6) ... (gp?.max ?? 6)
        // Most tunes stay within ±6 dB, so the faders use that finer scale until a band goes past it.
        let gainRange = bands.allSatisfy { abs($0.gainDb) <= 6 } && gainLimits.contains(6) && gainLimits.contains(-6) ? -6 ... 6 : gainLimits
        let qRange = (qp?.min ?? 0.27) ... (qp?.max ?? 15)

        Panel(title: "Parametric EQ · CH\(channelNumber(ch)) · \(bands.count) bands") {
            Hint("Click a band number to switch it off. ↑ ↓ in a field steps its value.")
        } content: {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .trailing, spacing: BandColumn.spacing) {
                    Text("Band").frame(height: BandColumn.numberH)
                    Text("dB").frame(height: BandColumn.dbH)
                    Spacer(minLength: 0)
                    Text("Hz").frame(height: BandColumn.fieldH)
                    Text("Q").frame(height: BandColumn.fieldH)
                    Text("").frame(height: RegionRuler.height)
                }
                .font(.system(size: 12)).foregroundStyle(Theme.faint)
                .padding(.vertical, BandColumn.vpad)
                .frame(width: 34)
                GeometryReader { geo in
                    let n = CGFloat(max(bands.count, 1))
                    let col = min(max((geo.size.width - (n - 1) * Self.gap) / n, 46), 90)
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            VStack(alignment: .leading, spacing: BandColumn.spacing) {
                                HStack(spacing: Self.gap) {
                                    ForEach(Array(bands.enumerated()), id: \.offset) { i, b in
                                        BandColumn(index: i, band: b, width: col, selected: c.selectedBand == i, gainRange: gainRange, gainLimits: gainLimits, qRange: qRange,
                                                   select: { c.selectedBand = i }) { c.setPeqBand(ch, i, $0) }
                                            .id(i)
                                    }
                                }
                                .frame(height: max(geo.size.height - RegionRuler.height - BandColumn.spacing, 100))
                                RegionRuler(bands: bands, column: col, gap: Self.gap)
                            }
                        }
                        .onChange(of: c.selectedBand) { _, i in withAnimation(.snappy(duration: 0.2)) { proxy.scrollTo(i) } }
                    }
                }
            }
            .frame(minHeight: 200, maxHeight: .infinity)
        }
    }
}

/// Group labels under the fader bank: runs of neighbouring bands in the same range (Subwoofer, Mid-bass, …),
/// taken from each band's current centre frequency, so the labels follow the bands when they are moved.
struct RegionRuler: View {
    let bands: [PeqBand]
    let column: CGFloat, gap: CGFloat
    static let height: CGFloat = 28

    var body: some View {
        HStack(spacing: gap) {
            ForEach(Array(runs().enumerated()), id: \.offset) { _, r in
                VStack(spacing: 4) {
                    Path { p in
                        p.move(to: CGPoint(x: 0.5, y: 5)); p.addLine(to: CGPoint(x: 0.5, y: 0.5))
                        p.addLine(to: CGPoint(x: width(r.count) - 0.5, y: 0.5)); p.addLine(to: CGPoint(x: width(r.count) - 0.5, y: 5))
                    }
                    .stroke(Theme.borderStrong, lineWidth: 1)
                    .frame(height: 5)
                    Text(width(r.count) < 64 ? String(r.region.rawValue.prefix(4)) + "." : r.region.rawValue)
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.muted).lineLimit(1)
                }
                .frame(width: width(r.count))
                .help("\(r.region.rawValue): \(r.region.range)")
            }
        }
        .frame(height: Self.height)
    }

    private func width(_ n: Int) -> CGFloat { CGFloat(n) * column + CGFloat(n - 1) * gap }

    private func runs() -> [(region: EqRegion, count: Int)] {
        var out: [(region: EqRegion, count: Int)] = []
        for b in bands {
            let r = EqRegion.of(Double(b.fc))
            if let last = out.last, last.region == r { out[out.count - 1].count += 1 } else { out.append((r, 1)) }
        }
        return out
    }
}

struct BandColumn: View {
    let index: Int
    let band: PeqBand
    let width: CGFloat
    let selected: Bool
    let gainRange: ClosedRange<Double>, gainLimits: ClosedRange<Double>
    let qRange: ClosedRange<Double>
    let select: () -> Void
    let onChange: (PeqBand) -> Void

    static let spacing: CGFloat = 5, numberH: CGFloat = 20, dbH: CGFloat = 16, fieldH: CGFloat = 24, vpad: CGFloat = 6

    var body: some View {
        let font: CGFloat = width >= 58 ? 12 : 11
        VStack(spacing: Self.spacing) {
            Button { var v = band; v.bypass.toggle(); onChange(v) } label: {
                Text("\(index + 1)")
                    .font(Theme.mono(13, .semibold))
                    .strikethrough(band.bypass)
                    .foregroundStyle(band.bypass ? Theme.danger : (selected ? Theme.accent : Theme.text))
                    .frame(width: width - 2, height: Self.numberH)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(band.bypass ? "Band \(index + 1) is off. Click to turn it on." : "Click to switch band \(index + 1) off")
            Text(band.bypass ? "off" : String(format: "%+.1f", band.gainDb))
                .font(Theme.mono(font, .medium))
                .foregroundStyle(band.bypass ? Theme.danger : (band.gainDb == 0 ? Theme.faint : (band.gainDb > 0 ? Theme.gainUp : Theme.gainDown)))
                .frame(height: Self.dbH)
            VFader(value: Double(band.gainDb), range: gainRange, limits: gainLimits, step: 0.1, highlighted: selected, dimmed: band.bypass, signed: true, onBegin: select) {
                var v = band; v.gainDb = Float($0); onChange(v)
            }
            .frame(width: min(width - 8, 40))
            .frame(maxHeight: .infinity)
            NumberField(value: Double(band.fc), range: 20 ... 22000, step: 1, display: compactHz, width: width - 4, fontSize: font, height: Self.fieldH) {
                var v = band; v.fc = UInt32($0); onChange(v)
            }
            NumberField(value: Double(band.q), range: qRange, step: 0.01, format: "%.2f", width: width - 4, fontSize: font, height: Self.fieldH) {
                var v = band; v.q = Float($0); onChange(v)
            }
        }
        .padding(.vertical, Self.vpad)
        .frame(width: width)
        .background(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
            .fill(band.bypass ? Theme.danger.opacity(selected ? 0.20 : 0.12) : (selected ? Theme.raised : Theme.surface)))
        .overlay(alignment: .top) { Rectangle().fill(selected ? Theme.accent : (band.bypass ? Theme.danger : .clear)).frame(height: 2) }
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded(select))
    }
}

// MARK: - Preset banks

/// Five banks on the Tune page, mapped to the DSP's user slots 2–6 (slot 1 is the factory default).
/// Save and load also carry crossover, master and boosts through `McuPresetExtras`.
struct PresetBanksPanel: View {
    @Environment(DeviceController.self) private var c
    @State private var bank = 1
    @State private var confirm: Action?

    enum Action: Identifiable { case load, save; var id: Self { self } }

    private func slot(_ b: Int) -> Int { b + 1 }

    var body: some View {
        let p = c.state.presets
        let used = { (b: Int) -> Bool in (p?.validMask ?? 0) & (1 << UInt32(slot(b))) != 0 }
        let current = Int(p?.currentPreset ?? 0) - 1
        Panel(title: "Presets") {
            Hint("Banks 1–5 are DSP slots 2–6")
        } content: {
            HStack(spacing: 0) {
                ForEach(1 ... 5, id: \.self) { b in
                    if b > 1 { Rectangle().fill(Theme.border).frame(width: 1) }
                    Button { bank = b } label: {
                        VStack(spacing: 2) {
                            Text("\(b)").font(Theme.mono(13, .semibold))
                                .foregroundStyle(bank == b ? Theme.text : (used(b) ? Theme.muted : Theme.faint))
                            Text(used(b) ? (c.state.presetNames[slot(b)] ?? "Bank \(b)") : "Empty")
                                .font(.system(size: 9)).foregroundStyle(Theme.faint).lineLimit(1)
                            Text(current == b ? "loaded" : " ").font(Theme.mono(8)).foregroundStyle(Theme.muted)
                        }
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(bank == b ? Theme.raised : .clear)
                        .overlay(alignment: .top) { Rectangle().fill(bank == b ? Theme.accent : .clear).frame(height: 2) }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .background(Theme.field)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.border))
            HStack(spacing: 8) {
                Text(status(used: used(bank))).font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(2)
                Spacer(minLength: 6)
                Button("Load") { confirm = .load }.disabled(!c.writesEnabled || !used(bank))
                Button("Save") { if used(bank) { confirm = .save } else { save() } }.disabled(!c.writesEnabled)
            }
            .buttonStyle(.bordered).controlSize(.small)
        }
        .onAppear { if (1 ... 5).contains(current) { bank = current } }
        .confirmationDialog(confirm == .load ? "Load bank \(bank)?" : "Replace bank \(bank)?",
                            isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), titleVisibility: .visible) {
            if confirm == .load {
                Button("Load bank \(bank)") { c.recallPreset(slot: slot(bank)) }
            } else {
                Button("Replace bank \(bank)", role: .destructive) { save() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(confirm == .load
                 ? "The DSP switches to bank \(bank) and the app reads it back. Settings you haven't saved to a bank are replaced."
                 : "Bank \(bank) will hold the current EQ, delays and levels, plus crossover, master and boosts.")
        }
    }

    private func save() { c.storePreset(slot: slot(bank), name: c.state.presetNames[slot(bank)] ?? "Bank \(bank)") }

    private func status(used: Bool) -> String {
        if !c.writesEnabled { return "Turn writes on to load or save banks." }
        if !used { return "Empty. Save stores the current settings here." }
        return c.presetExtrasSlots.contains(slot(bank))
            ? "Includes crossover, master and boosts."
            : "EQ, delays and levels only. Crossover, master and boosts weren't saved with it on this Mac."
    }
}

// MARK: - Master

/// Master volume at the end of the channel strips: same layout as a channel, for all outputs.
struct MasterStripTop: View {
    @Environment(DeviceController.self) private var c
    var stacked = false

    var body: some View {
        let g = c.state.master ?? GainValue()
        let p = c.model?.param("MCUGAIN", "Gain")
        let range = (p?.min ?? -60) ... (p?.max ?? 15)
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Master").font(.system(size: 13, weight: .semibold)).foregroundStyle(g.mute ? Theme.danger : Theme.master).fixedSize()
                    .help("Master volume for all outputs")
                if stacked { Text("All outputs").font(.system(size: 12)).foregroundStyle(Theme.faint).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                Slider(value: Binding(get: { Double(g.db) }, set: { var v = g; v.db = Float(($0 * 10).rounded() / 10); c.setMaster(v) }), in: range)
                    .controlSize(.mini).tint(Theme.master)
                NumberField(value: Double(g.db), range: range, step: 0.1, format: "%.1f", width: 50, fontSize: 12) {
                    var v = g; v.db = Float($0); c.setMaster(v)
                }
            }
            .opacity(g.mute ? 0.45 : 1)
            HStack(spacing: 4) {
                Chip(title: "Mute", isOn: g.mute, onColor: Theme.danger, help: "Mute every output") { var v = g; v.mute.toggle(); c.setMaster(v) }
                Spacer(minLength: 0)
                Text("dB").font(Theme.mono(9)).foregroundStyle(Theme.faint)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(g.mute ? Theme.danger.opacity(0.16) : Theme.master.opacity(0.09))
        .overlay(alignment: .top) { Rectangle().fill(g.mute ? Theme.danger : Theme.master).frame(height: 2) }
    }
}
