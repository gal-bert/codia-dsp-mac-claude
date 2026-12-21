import CodiaKit
import SwiftUI

/// Time alignment: a top-down line drawing of the car (right-hand drive) with each output placed by its
/// speaker assignment. Each speaker's delay is an editable value beside it; the row underneath holds the slider
/// and bypass for the selected output.
struct TimeAlignmentPanel: View {
    @Environment(DeviceController.self) private var c
    @AppStorage("delayUnit") private var unit = "ms"

    var body: some View {
        let maxMs = c.model?.param("DELAY", "Time")?.max ?? 25
        Panel(title: "Time Alignment") {
            Picker("", selection: $unit) { Text("ms").tag("ms"); Text("cm").tag("cm") }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small).frame(width: 84)
        } content: {
            CarView(maxMs: maxMs).frame(minHeight: 240, maxHeight: .infinity)
            Rectangle().fill(Theme.border).frame(height: 1)
            DelayRow(ch: c.selectedChannel, unit: unit, maxMs: maxMs)
        }
    }
}

struct DelayRow: View {
    @Environment(DeviceController.self) private var c
    let ch: String, unit: String, maxMs: Double

    var body: some View {
        let d = c.state.delays[ch] ?? DelayValue()
        let k = unit == "cm" ? 34.0 : 1.0     // AppCommon.MsToOther: 340 m/s
        let selected = c.selectedChannel == ch
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text("CH\(channelNumber(ch))").font(.system(size: 11, weight: .semibold)).foregroundStyle(selected ? Theme.text : Theme.muted)
                Text(channelName(c, ch)).font(.system(size: 9)).foregroundStyle(Theme.faint).lineLimit(1)
            }
            .frame(width: 54, alignment: .leading)
            Slider(value: Binding(get: { Double(d.ms) * k }, set: { var v = d; v.ms = Float((($0 / k) / 0.02).rounded() * 0.02); c.setDelay(ch, v) }),
                   in: 0 ... maxMs * k)
                .controlSize(.mini).tint(Theme.muted)
                .opacity(d.bypass ? 0.4 : 1)
            NumberField(value: Double(d.ms) * k, range: 0 ... maxMs * k, step: unit == "cm" ? 0.5 : 0.02,
                        format: unit == "cm" ? "%.1f" : "%.2f", width: 50, fontSize: 10) { var v = d; v.ms = Float($0 / k); c.setDelay(ch, v) }
            Text(unit).font(Theme.mono(9)).foregroundStyle(Theme.faint).frame(width: 14, alignment: .leading)
            Chip(title: "Bypass", isOn: d.bypass, help: "Bypass the delay on this output") { var v = d; v.bypass.toggle(); c.setDelay(ch, v) }
        }
        .padding(.leading, 8).padding(.trailing, 2)
        .frame(height: 28)
        .background(selected ? Theme.raised : .clear)
        .overlay(alignment: .leading) { Rectangle().fill(selected ? Theme.accent : .clear).frame(width: 2) }
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { c.selectedChannel = ch })
    }
}

struct CarView: View {
    @Environment(DeviceController.self) private var c
    @AppStorage("delayUnit") private var unit = "ms"
    var maxMs: Double = 25

    /// Width / length of the drawing, and the length it stands for, so delays can be drawn as distance.
    private let aspect: CGFloat = 0.46
    private let lengthCm: CGFloat = 460
    /// Width of a delay value beside the car, and the gap between it and the car body.
    private let tagW: CGFloat = 58, gap: CGFloat = 22
    /// Driver's head, right-hand drive.
    static let listener = CGPoint(x: 0.67, y: 0.47)

    var body: some View {
        GeometryReader { geo in
            let h = max(min(geo.size.height - 6, (geo.size.width - 2 * (tagW + gap)) / aspect), 40)
            let w = h * aspect
            let car = CGRect(x: (geo.size.width - w) / 2, y: (geo.size.height - h) / 2, width: w, height: h)
            let pts = placements()
            let p = { (n: CGPoint) -> CGPoint in CGPoint(x: car.minX + n.x * car.width, y: car.minY + n.y * car.height) }
            let tags = tagPositions(pts, car: car, p: p, height: geo.size.height)
            let cmToPx = car.height / lengthCm
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    drawCar(ctx, car)
                    drawScale(ctx, origin: CGPoint(x: 2, y: 16), cmToPx: cmToPx)
                    for s in pts {
                        let d = c.state.delays[s.ch] ?? DelayValue()
                        let centre = p(s.pos)
                        let sel = s.ch == c.selectedChannel
                        if let t = tags[s.ch] {
                            // Leader from the value to its speaker.
                            let dir: CGFloat = t.x < centre.x ? 1 : -1
                            let edge = CGPoint(x: t.x + dir * (tagW / 2 + 2), y: t.y)
                            ctx.stroke(Path { q in q.move(to: edge); q.addLine(to: CGPoint(x: edge.x + dir * 6, y: t.y)); q.addLine(to: centre) },
                                       with: .color(sel ? Theme.accent : Theme.borderStrong), lineWidth: 1)
                        }
                        if sel {
                            ctx.stroke(Path { q in q.move(to: centre); q.addLine(to: p(Self.listener)) },
                                       with: .color(Theme.accent.opacity(0.7)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                        }
                        guard !d.bypass, d.ms > 0 else { continue }
                        let r = CGFloat(d.ms) * 34 * cmToPx
                        ctx.stroke(Path(ellipseIn: CGRect(x: centre.x - r, y: centre.y - r, width: 2 * r, height: 2 * r)),
                                   with: .color(sel ? Theme.accent : Theme.faint.opacity(0.7)),
                                   style: StrokeStyle(lineWidth: 1, dash: sel ? [] : [3, 3]))
                    }
                    drawListener(ctx, at: p(Self.listener))
                }
                .allowsHitTesting(false)

                ForEach(pts, id: \.ch) { s in
                    SpeakerDot(ch: s.ch).position(p(s.pos))
                    if let t = tags[s.ch] { DelayTag(ch: s.ch, unit: unit, maxMs: maxMs, width: tagW).position(t) }
                }
            }
        }
    }

    /// Each speaker's value sits outside the car on its own side, at the speaker's height, nudged apart so none overlap.
    private func tagPositions(_ pts: [Placement], car: CGRect, p: (CGPoint) -> CGPoint, height: CGFloat) -> [String: CGPoint] {
        var out: [String: CGPoint] = [:]
        for left in [true, false] {
            let side = pts.filter { left ? $0.pos.x < 0.5 : $0.pos.x >= 0.5 }.sorted { $0.pos.y < $1.pos.y }
            let x = left ? car.minX - gap - tagW / 2 : car.maxX + gap + tagW / 2
            var last = -CGFloat.infinity
            var ys: [CGFloat] = []
            for s in side { let y = max(p(s.pos).y, last + 26); ys.append(y); last = y }
            // If the column runs off the bottom, slide it up.
            if let maxY = ys.last, maxY > height - 11 { ys = ys.map { $0 - (maxY - (height - 11)) } }
            for (s, y) in zip(side, ys) { out[s.ch] = CGPoint(x: x, y: y) }
        }
        return out
    }

    struct Placement { let ch: String; let pos: CGPoint }

    /// Places every output by its OUTMODE site / side / speaker type. Outputs sharing a spot are stacked.
    private func placements() -> [Placement] {
        var used: [String: Int] = [:]
        var out: [Placement] = []
        for ch in c.model?.outputs ?? [] {
            guard let o = c.state.outputModes[ch], o.speaker != 0 else { continue }
            var pt = Self.spot(o)
            let key = "\(Int(pt.x * 100)),\(Int(pt.y * 100))"
            let n = used[key, default: 0]
            used[key] = n + 1
            pt.y += CGFloat(n) * 0.055
            out.append(Placement(ch: ch, pos: pt))
        }
        return out
    }

    static func spot(_ o: OutputModeValue) -> CGPoint {
        let side: CGFloat? = o.side == 1 ? 0 : o.side == 2 ? 1 : nil   // nil = centre
        func x(_ inset: CGFloat) -> CGFloat { side.map { $0 == 0 ? inset : 1 - inset } ?? 0.5 }
        if o.speaker == 8 || o.site == 3 {                                // subwoofer / unplaced → boot
            return CGPoint(x: side.map { $0 == 0 ? 0.37 : 0.63 } ?? 0.5, y: 0.90)
        }
        switch o.site {
        case 0:   // front
            if side == nil { return CGPoint(x: 0.5, y: 0.31) }
            switch o.speaker {
            case 4: return CGPoint(x: x(0.17), y: 0.29)                    // tweeter at the A-pillar
            case 2, 6: return CGPoint(x: x(0.11), y: 0.35)                 // mid on the dash corner
            default: return CGPoint(x: x(0.06), y: 0.43)                   // door
            }
        case 1:   // rear
            if side == nil { return CGPoint(x: 0.5, y: 0.80) }
            return CGPoint(x: x(o.speaker == 4 ? 0.15 : 0.06), y: o.speaker == 4 ? 0.75 : 0.66)
        default:  // centre
            return CGPoint(x: x(0.3), y: 0.31)
        }
    }

    private func drawCar(_ ctx: GraphicsContext, _ r: CGRect) {
        func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * r.width, y: r.minY + y * r.height) }
        func R(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: r.minX + x * r.width, y: r.minY + y * r.height, width: w * r.width, height: h * r.height) }
        let line = Theme.borderStrong, detail = Theme.border

        // Centre line
        ctx.stroke(Path { p in p.move(to: P(0.5, -0.02)); p.addLine(to: P(0.5, 1.02)) }, with: .color(detail), style: StrokeStyle(lineWidth: 1, dash: [6, 4]))
        // Wheels
        for (x, y) in [(-0.04, 0.14), (0.94, 0.14), (-0.04, 0.74), (0.94, 0.74)] as [(CGFloat, CGFloat)] {
            ctx.stroke(Path(roundedRect: R(x, y, 0.10, 0.11), cornerRadius: 2), with: .color(detail), lineWidth: 1)
        }
        // Mirrors
        for x in [-0.07, 0.97] as [CGFloat] {
            ctx.stroke(Path(roundedRect: R(x, 0.265, 0.10, 0.03), cornerRadius: 2), with: .color(detail), lineWidth: 1)
        }
        // Body
        var body = Path()
        body.move(to: P(0.5, 0))
        body.addQuadCurve(to: P(0.95, 0.07), control: P(0.93, 0.0))
        body.addLine(to: P(0.98, 0.45))
        body.addLine(to: P(0.96, 0.93))
        body.addQuadCurve(to: P(0.5, 1.0), control: P(0.94, 1.0))
        body.addQuadCurve(to: P(0.04, 0.93), control: P(0.06, 1.0))
        body.addLine(to: P(0.02, 0.45))
        body.addLine(to: P(0.05, 0.07))
        body.addQuadCurve(to: P(0.5, 0), control: P(0.07, 0.0))
        body.closeSubpath()
        ctx.fill(body, with: .color(Theme.field))
        ctx.stroke(body, with: .color(line), lineWidth: 1)
        // Windscreen, cabin, rear window
        var ws = Path()
        ws.move(to: P(0.13, 0.22)); ws.addQuadCurve(to: P(0.87, 0.22), control: P(0.5, 0.18)); ws.addLine(to: P(0.80, 0.31)); ws.addLine(to: P(0.20, 0.31)); ws.closeSubpath()
        ctx.stroke(ws, with: .color(detail), lineWidth: 1)
        ctx.stroke(Path(roundedRect: R(0.11, 0.31, 0.78, 0.47), cornerRadius: 4), with: .color(detail), lineWidth: 1)
        var rw = Path()
        rw.move(to: P(0.2, 0.78)); rw.addLine(to: P(0.8, 0.78)); rw.addLine(to: P(0.85, 0.84)); rw.addQuadCurve(to: P(0.15, 0.84), control: P(0.5, 0.87)); rw.closeSubpath()
        ctx.stroke(rw, with: .color(detail), lineWidth: 1)
        // Seats (front pair, rear bench) and the steering wheel on the right
        for x in [0.21, 0.57] as [CGFloat] {
            ctx.stroke(Path(roundedRect: R(x, 0.40, 0.22, 0.13), cornerRadius: 3), with: .color(detail), lineWidth: 1)
        }
        ctx.stroke(Path(roundedRect: R(0.19, 0.61, 0.62, 0.12), cornerRadius: 3), with: .color(detail), lineWidth: 1)
        ctx.stroke(Path(ellipseIn: R(0.57, 0.345, 0.2, 0.035)), with: .color(Theme.muted), lineWidth: 1)
    }

    private func drawListener(_ ctx: GraphicsContext, at p: CGPoint) {
        ctx.stroke(Path(ellipseIn: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)), with: .color(Theme.text), lineWidth: 1)
        ctx.stroke(Path { q in
            q.move(to: CGPoint(x: p.x - 9, y: p.y)); q.addLine(to: CGPoint(x: p.x + 9, y: p.y))
            q.move(to: CGPoint(x: p.x, y: p.y - 9)); q.addLine(to: CGPoint(x: p.x, y: p.y + 9))
        }, with: .color(Theme.text), lineWidth: 1)
        ctx.draw(Text("driver").font(Theme.mono(9)).foregroundStyle(Theme.muted), at: CGPoint(x: p.x, y: p.y + 17))
    }

    private func drawScale(_ ctx: GraphicsContext, origin o: CGPoint, cmToPx: CGFloat) {
        let len = 100 * cmToPx
        ctx.stroke(Path { q in
            q.move(to: CGPoint(x: o.x, y: o.y - 3)); q.addLine(to: CGPoint(x: o.x, y: o.y + 3))
            q.move(to: o); q.addLine(to: CGPoint(x: o.x + len, y: o.y))
            q.move(to: CGPoint(x: o.x + len, y: o.y - 3)); q.addLine(to: CGPoint(x: o.x + len, y: o.y + 3))
        }, with: .color(Theme.muted), lineWidth: 1)
        ctx.draw(Text("1 m ≈ 2.94 ms").font(Theme.mono(9)).foregroundStyle(Theme.faint), at: CGPoint(x: o.x, y: o.y - 11), anchor: .leading)
    }
}

/// A speaker's delay beside it on the car: editable, arrow keys step it, dimmed when the delay is bypassed.
struct DelayTag: View {
    @Environment(DeviceController.self) private var c
    let ch: String, unit: String, maxMs: Double
    var width: CGFloat = 50

    var body: some View {
        let d = c.state.delays[ch] ?? DelayValue()
        let k = unit == "cm" ? 34.0 : 1.0
        NumberField(value: Double(d.ms) * k, range: 0 ... maxMs * k, step: unit == "cm" ? 0.5 : 0.02,
                    format: unit == "cm" ? "%.1f" : "%.2f", width: width, fontSize: 12) { var v = d; v.ms = Float($0 / k); c.setDelay(ch, v) }
            .opacity(d.bypass ? 0.4 : 1)
            .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                .strokeBorder(c.selectedChannel == ch ? Theme.accent : .clear))
            .help("CH\(channelNumber(ch)) delay in \(unit)\(d.bypass ? " (bypassed)" : "")")
    }
}

struct SpeakerDot: View {
    @Environment(DeviceController.self) private var c
    let ch: String

    var body: some View {
        let sel = c.selectedChannel == ch
        let muted = c.state.gains[ch]?.mute ?? false
        Button { c.selectedChannel = ch } label: {
            Text("\(channelNumber(ch))")
                .font(Theme.mono(11, .semibold))
                .foregroundStyle(sel ? Color.black : (muted ? Theme.danger : Theme.text))
                .frame(width: 22, height: 22)
                .background(Circle().fill(sel ? (muted ? Theme.danger : Theme.accent) : (muted ? Theme.danger.opacity(0.18) : Theme.field)))
                .overlay(Circle().strokeBorder(sel ? Color.white : (muted ? Theme.danger : Theme.text), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help("CH\(channelNumber(ch)) · \(channelName(c, ch))\(muted ? " (muted)" : "")")
    }
}
