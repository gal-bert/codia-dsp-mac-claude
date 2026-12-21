import SwiftUI

/// Native slider plus an editable number. Each drag step is committed (the controller coalesces writes).
struct ValueSlider: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    var step: Double = 0.1
    var unit: String = ""
    var format: String = "%.1f"
    var logScale = false
    var width: CGFloat = 220
    let onChange: (Double) -> Void

    var body: some View {
        HStack(spacing: 8) {
            if !title.isEmpty { Text(title).font(.system(size: 12)).foregroundStyle(Theme.muted).frame(width: 64, alignment: .leading) }
            Slider(value: Binding(get: { toSlider(value) }, set: { onChange(snap(fromSlider($0))) }), in: 0 ... 1)
                .controlSize(.small)
                .tint(Theme.muted)
                .frame(minWidth: 90, idealWidth: width, maxWidth: width)
            NumberField(value: value, range: range, step: step, format: format, width: 58, onChange: onChange)
            if !unit.isEmpty { Text(unit).font(Theme.mono(10)).foregroundStyle(Theme.faint).frame(width: 22, alignment: .leading) }
        }
    }

    private func snap(_ v: Double) -> Double { step > 0 ? (v / step).rounded() * step : v }
    private func toSlider(_ v: Double) -> Double {
        let c = min(max(v, range.lowerBound), range.upperBound)
        if logScale { return log(c / range.lowerBound) / log(range.upperBound / range.lowerBound) }
        return (c - range.lowerBound) / (range.upperBound - range.lowerBound)
    }
    private func fromSlider(_ t: Double) -> Double {
        if logScale { return range.lowerBound * pow(range.upperBound / range.lowerBound, t) }
        return range.lowerBound + t * (range.upperBound - range.lowerBound)
    }
}

/// Compact editable number. Accepts "1k" / "2.5k" and units. Clamped and snapped before `onChange`.
struct NumberField: View {
    let value: Double
    let range: ClosedRange<Double>
    var step: Double = 0
    var format: String = "%.1f"
    var display: ((Double) -> String)? = nil
    var width: CGFloat = 52
    var fontSize: CGFloat = 12
    var height: CGFloat = 22
    let onChange: (Double) -> Void

    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.plain)
            .font(Theme.mono(fontSize))
            .foregroundStyle(Theme.text)
            .multilineTextAlignment(.trailing)
            .padding(.horizontal, 5)
            .frame(width: width, height: height)
            .background(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous).fill(Theme.field))
            .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                .strokeBorder(focused ? Theme.accent : Theme.border, lineWidth: 1))
            .focused($focused)
            .onSubmit(commit)
            .onChange(of: focused) { _, f in if !f { commit() } }
            .onAppear { text = show(value) }
            // Follow outside changes (a preset load, a knob drag) unless the user has typed something else here.
            .onChange(of: value) { old, v in if !focused || text == show(old) { text = show(v) } }
            .onKeyPress(.upArrow, phases: [.down, .repeat]) { press in nudge(+1, press); return .handled }
            .onKeyPress(.downArrow, phases: [.down, .repeat]) { press in nudge(-1, press); return .handled }
            .help("↑ / ↓ change by \(stepLabel), with Shift by 10×")
    }

    private var arrowStep: Double { step > 0 ? step : 1 }
    private var stepLabel: String { arrowStep < 1 ? String(format: arrowStep < 0.1 ? "%.2f" : "%.1f", arrowStep) : String(format: "%.0f", arrowStep) }

    private func show(_ v: Double) -> String { display?(v) ?? String(format: format, v) }

    private func parse(_ raw: String) -> Double? {
        var s = raw.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: ",", with: ".")
        var mult = 1.0
        for suffix in ["hz", "db", "ms", "cm"] where s.hasSuffix(suffix) { s.removeLast(suffix.count) }
        s = s.trimmingCharacters(in: .whitespaces)
        if s.hasSuffix("k") { mult = 1000; s.removeLast() }
        return Double(s).map { $0 * mult }
    }

    private func apply(_ raw: Double) {
        var v = min(max(raw, range.lowerBound), range.upperBound)
        if step > 0 { v = (v / step).rounded() * step }
        if v != value { onChange(v) }
        text = show(v)
    }

    private func commit() {
        guard let parsed = parse(text) else { text = show(value); return }
        apply(parsed)
    }

    /// Arrow keys: one step per press from what is in the field (typed or not), clamped to the range.
    private func nudge(_ dir: Double, _ press: KeyPress) {
        let base = parse(text) ?? value
        apply(base + dir * arrowStep * (press.modifiers.contains(.shift) ? 10 : 1))
    }
}

/// Small toggle button with a square-ish shape. On = filled; the fill colour says what "on" means.
struct Chip: View {
    let title: String
    let isOn: Bool
    var onColor: Color = Theme.text
    var help: String = ""
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 7)
                .frame(minWidth: 26, minHeight: 22)
                .foregroundStyle(isOn ? (onColor == Theme.text ? Color.black : Color.white) : Theme.muted)
                .background(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous).fill(isOn ? onColor : Color.clear))
                .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous).strokeBorder(isOn ? Color.clear : Theme.borderStrong))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// Vertical fader. Drag to move (relative), double-click to return to `center`.
struct VFader: View {
    let value: Double
    let range: ClosedRange<Double>
    var center: Double = 0
    var step: Double = 0.1
    var highlighted = false
    var dimmed = false
    var onBegin: () -> Void = {}
    let onChange: (Double) -> Void

    @State private var start: Double?

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height, w = geo.size.width
            let capH: CGFloat = 8
            let usable = max(h - capH, 1)
            let lo = range.lowerBound, hi = range.upperBound
            let y = { (v: Double) -> CGFloat in capH / 2 + CGFloat((hi - min(max(v, lo), hi)) / (hi - lo)) * usable }
            let yv = y(value), yc = y(center)
            let fill = dimmed ? Theme.faint : (highlighted ? Theme.accent : Theme.text)
            ZStack {
                Path { p in
                    for i in 0 ... 4 {
                        let yy = y(lo + Double(i) * (hi - lo) / 4)
                        p.move(to: CGPoint(x: w / 2 - 7, y: yy)); p.addLine(to: CGPoint(x: w / 2 - 4, y: yy))
                    }
                    p.move(to: CGPoint(x: w / 2 + 4, y: yc)); p.addLine(to: CGPoint(x: w / 2 + 7, y: yc))
                }
                .stroke(Theme.borderStrong, lineWidth: 1)
                Rectangle().fill(Theme.border).frame(width: 2, height: usable).position(x: w / 2, y: h / 2)
                Rectangle().fill(fill).frame(width: 2, height: max(abs(yc - yv), 0.5)).position(x: w / 2, y: (yc + yv) / 2)
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(dimmed ? Theme.raised : Theme.text)
                    .overlay(RoundedRectangle(cornerRadius: 2, style: .continuous).strokeBorder(highlighted ? Theme.accent : Theme.borderStrong))
                    .frame(width: min(w - 8, 18), height: capH)
                    .position(x: w / 2, y: yv)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in drag(g.translation.height, usable: usable, lo: lo, hi: hi) }
                    .onEnded { g in drag(g.translation.height, usable: usable, lo: lo, hi: hi); start = nil }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded { if value != center { onChange(center) } })
        }
    }

    private func drag(_ dy: CGFloat, usable: CGFloat, lo: Double, hi: Double) {
        if start == nil { start = value; onBegin() }
        var v = min(max((start ?? value) - Double(dy / usable) * (hi - lo), lo), hi)
        if step > 0 { v = (v / step).rounded() * step }
        if v != value { onChange(v) }
    }
}

/// Rotary control. Drag up/down (about 240 pt for the full range), arrow keys move one `step`,
/// double-click resets to `center`, and the field below takes a typed value.
struct Knob: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    var center: Double = 0
    var step: Double = 0.1
    var unit = "dB"
    var format = "%+.1f"
    var size: CGFloat = 52
    var caption = ""
    var tint: Color = Theme.text
    let onChange: (Double) -> Void

    @State private var start: Double?
    @FocusState private var focused: Bool

    private func frac(_ v: Double) -> Double { (min(max(v, range.lowerBound), range.upperBound) - range.lowerBound) / (range.upperBound - range.lowerBound) }

    var body: some View {
        let t = frac(value), tc = frac(center)
        VStack(spacing: 6) {
            ZStack {
                Circle().trim(from: 0, to: 0.75)
                    .stroke(Theme.border, style: StrokeStyle(lineWidth: 2, lineCap: .butt))
                    .rotationEffect(.degrees(135))
                Circle().trim(from: min(t, tc) * 0.75, to: max(t, tc) * 0.75)
                    .stroke(focused ? Theme.accent : tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .butt))
                    .rotationEffect(.degrees(135))
                Circle().fill(Theme.raised).overlay(Circle().strokeBorder(Theme.borderStrong)).padding(7)
                Rectangle().fill(Theme.text).frame(width: 1.5, height: size * 0.2)
                    .offset(y: -(size / 2 - 7) + size * 0.14)
                    .rotationEffect(.degrees(-135 + t * 270))
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onKeyPress(.upArrow) { nudge(+1); return .handled }
            .onKeyPress(.rightArrow) { nudge(+1); return .handled }
            .onKeyPress(.downArrow) { nudge(-1); return .handled }
            .onKeyPress(.leftArrow) { nudge(-1); return .handled }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in focused = true; turn(g.translation.height) }
                    .onEnded { g in turn(g.translation.height); start = nil }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded { if value != center { onChange(center) } })
            NumberField(value: value, range: range, step: step, format: format, width: 60, onChange: onChange)
            VStack(spacing: 1) {
                Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text)
                if !caption.isEmpty { Text(caption).font(.system(size: 10)).foregroundStyle(Theme.faint) }
            }
        }
        .help("Drag up or down, or click and use the arrow keys (\(String(format: "%.1f", step)) \(unit) per press). Double-click resets.")
    }

    private func set(_ raw: Double) {
        var v = min(max(raw, range.lowerBound), range.upperBound)
        if step > 0 { v = (v / step).rounded() * step }
        if v != value { onChange(v) }
    }
    private func nudge(_ dir: Double) { set(value + dir * step) }
    private func turn(_ dy: CGFloat) {
        if start == nil { start = value }
        set((start ?? value) - Double(dy / 240) * (range.upperBound - range.lowerBound))
    }
}

func compactHz(_ f: Double) -> String {
    f >= 1000 ? String(format: f >= 10000 ? "%.1fk" : "%.2fk", f / 1000).replacingOccurrences(of: ".00k", with: "k") : String(format: "%.0f", f)
}
