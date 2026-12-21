import SwiftUI

/// Design tokens. Flat black surfaces, 1 px borders, one accent with one job (the current selection),
/// red only for mute and live writes. Numbers are set in SF Mono so columns of values line up.
enum Theme {
    static let bg = Color.black
    static let surface = Color(white: 0.039)          // #0a0a0a
    static let raised = Color(white: 0.075)           // #131313
    static let field = Color(white: 0.0)
    static let border = Color.white.opacity(0.10)
    static let borderStrong = Color.white.opacity(0.20)
    static let grid = Color.white.opacity(0.055)

    static let text = Color(white: 0.93)              // #ededed
    static let muted = Color(white: 0.63)             // #a1a1a1
    static let faint = Color(white: 0.42)

    static let accent = Color(red: 0.32, green: 0.66, blue: 1.00)   // selection
    static let danger = Color(red: 0.90, green: 0.28, blue: 0.30)   // mute, writes on
    static let caution = Color(red: 1.00, green: 0.70, blue: 0.14)  // built but not sent
    static let hpf = Color(red: 1.00, green: 0.62, blue: 0.26)      // high-pass: what it cuts, its handle
    static let lpf = Color(red: 0.68, green: 0.56, blue: 1.00)      // low-pass
    static let boost = Color(red: 0.30, green: 0.82, blue: 0.68)    // bass / mid / treble boost
    static let master = Color(red: 0.96, green: 0.80, blue: 0.36)   // the Master strip (all outputs)
    static let gainUp = Color(red: 0.74, green: 0.90, blue: 0.34)   // an EQ band raised above 0 dB
    static let gainDown = Color(red: 1.00, green: 0.42, blue: 0.40) // an EQ band cut below 0 dB

    /// One colour per output for the compare overlay (kept clear of the HPF / LPF / boost / selection colours).
    static let channelColors: [Color] = [
        Color(red: 1.00, green: 0.45, blue: 0.62),  // rose
        Color(red: 0.98, green: 0.86, blue: 0.30),  // yellow
        Color(red: 0.42, green: 0.80, blue: 1.00),  // sky
        Color(red: 0.62, green: 0.90, blue: 0.36),  // lime
        Color(red: 0.96, green: 0.56, blue: 0.92),  // magenta
        Color(red: 0.86, green: 0.72, blue: 0.52),  // sand
        Color(red: 0.55, green: 0.62, blue: 1.00),  // periwinkle
        Color(red: 0.95, green: 0.95, blue: 0.62),  // cream
    ]
    static func channel(_ i: Int) -> Color { channelColors[i % channelColors.count] }

    static let radius: CGFloat = 8        // panels
    static let controlRadius: CGFloat = 5 // fields, buttons, chips

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

extension View {
    /// Liquid Glass for chrome that floats over content (notices); a material before macOS 26.
    @ViewBuilder
    func floatingGlass(cornerRadius: CGFloat = 10) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self.background(.regularMaterial, in: shape).overlay(shape.strokeBorder(Theme.border))
        }
    }

    /// A flat bordered surface.
    func surface(_ fill: Color = Theme.surface, radius: CGFloat = Theme.radius) -> some View {
        background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.border))
    }
}

/// A titled section: header row, hairline, content.
struct Panel<Accessory: View, Content: View>: View {
    let title: String
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                Spacer(minLength: 8)
                accessory
            }
            .frame(height: 22)
            .padding(.horizontal, 16).padding(.vertical, 10)
            Rectangle().fill(Theme.border).frame(height: 1)
            VStack(alignment: .leading, spacing: 12) { content }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .surface()
    }
}

extension Panel where Accessory == EmptyView {
    init(title: String, @ViewBuilder content: () -> Content) {
        self.init(title: title, accessory: { EmptyView() }, content: content)
    }
}

/// Secondary text used for hints in panel headers.
struct Hint: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(size: 12)).foregroundStyle(Theme.faint).lineLimit(1) }
}
