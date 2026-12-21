import Foundation

// Magnitude response for the EQ graph. Replaces gdi.dll's FilterCurve with textbook formulas:
// PEQ bands as RBJ-cookbook peaking biquads at Fs = 48 kHz; crossovers as analog Butterworth,
// Bessel and Linkwitz-Riley prototypes. For display only; the DSP does its own maths.

public enum FilterResponse {
    public static let sampleRate = 48_000.0

    /// Magnitude in dB of one peaking band at frequency f.
    public static func peakingDb(_ b: PeqBand, at f: Double) -> Double {
        if b.bypass || abs(b.gainDb) < 0.001 { return 0 }
        let A = pow(10, Double(b.gainDb) / 40)
        let w0 = 2 * Double.pi * Double(b.fc) / sampleRate
        let alpha = sin(w0) / (2 * max(Double(b.q), 0.01))
        let cw = cos(w0)
        let b0 = 1 + alpha * A, b1 = -2 * cw, b2 = 1 - alpha * A
        let a0 = 1 + alpha / A, a1 = -2 * cw, a2 = 1 - alpha / A
        let w = 2 * Double.pi * f / sampleRate
        func mag2(_ c0: Double, _ c1: Double, _ c2: Double) -> Double {
            let re = c0 + c1 * cos(w) + c2 * cos(2 * w)
            let im = -(c1 * sin(w) + c2 * sin(2 * w))
            return re * re + im * im
        }
        return 10 * log10(mag2(b0, b1, b2) / mag2(a0, a1, a2))
    }

    public enum Family: String, Sendable { case butterworth, bessel, linkwitz }

    /// Parses "ButterWorth_24dB/Oct" → (.butterworth, order 4).
    public static func parseType(_ name: String) -> (Family, Int)? {
        let parts = name.split(separator: "_")
        guard parts.count == 2, let db = Int(parts[1].prefix { $0.isNumber }) else { return nil }
        let fam: Family
        switch parts[0].lowercased() {
        case "butterworth": fam = .butterworth
        case "bessel": fam = .bessel
        case "linkwitz": fam = .linkwitz
        default: return nil
        }
        return (fam, max(1, db / 6))
    }

    public static func label(_ name: String) -> String {
        guard let (fam, order) = parseType(name) else { return name }
        let f = fam == .butterworth ? "Butterworth" : fam == .bessel ? "Bessel" : "Linkwitz-Riley"
        return "\(f) \(order * 6) dB/oct"
    }

    // Bessel polynomial coefficients (ascending powers), normalised so |H| = -3 dB at ω = 1.
    private static let besselPoly: [Int: [Double]] = [
        1: [1, 1], 2: [3, 3, 1], 3: [15, 15, 6, 1], 4: [105, 105, 45, 10, 1],
        5: [945, 945, 420, 105, 15, 1], 6: [10395, 10395, 4725, 1260, 210, 21, 1],
        7: [135135, 135135, 62370, 17325, 3150, 378, 28, 1], 8: [2027025, 2027025, 945945, 270270, 51975, 6930, 630, 36, 1],
    ]
    private static let besselNorm: [Int: Double] = [1: 1.0, 2: 1.3617, 3: 1.7557, 4: 2.1139, 5: 2.4274, 6: 2.7034, 7: 2.9517, 8: 3.1796]

    private static func lowpassMag2(_ fam: Family, order n: Int, x: Double) -> Double {   // x = f / fc
        switch fam {
        case .butterworth: return 1 / (1 + pow(x, Double(2 * n)))
        case .linkwitz:
            let half = max(1, n / 2)
            let bw = 1 / (1 + pow(x, Double(2 * half)))
            return bw * bw
        case .bessel:
            guard let c = besselPoly[n], let k = besselNorm[n] else { return lowpassMag2(.butterworth, order: n, x: x) }
            let w = x * k
            var re = 0.0, im = 0.0
            for (p, a) in c.enumerated() {   // (jw)^p
                let v = a * pow(w, Double(p))
                switch p % 4 { case 0: re += v; case 1: im += v; case 2: re -= v; default: im -= v }
            }
            return (c[0] * c[0]) / (re * re + im * im)
        }
    }

    /// Crossover magnitude in dB. `high` = high-pass (HPF), else low-pass.
    public static func crossoverDb(_ x: CrossoverValue, typeName: String, high: Bool, at f: Double) -> Double {
        if x.bypass { return 0 }
        guard let (fam, order) = parseType(typeName) else { return 0 }
        let r = f / Double(max(x.fc, 1))
        let m2 = lowpassMag2(fam, order: order, x: high ? 1 / r : r)
        return 10 * log10(max(m2, 1e-12))
    }

    /// Total response of one output channel at the given frequencies.
    public static func channelDb(bands: [PeqBand], hpf: CrossoverValue?, lpf: CrossoverValue?, typeNames: [String],
                                 gainDb: Double = 0, frequencies: [Double]) -> [Double] {
        frequencies.map { f in
            var db = gainDb
            for b in bands { db += peakingDb(b, at: f) }
            if let h = hpf, Int(h.type) < typeNames.count { db += crossoverDb(h, typeName: typeNames[Int(h.type)], high: true, at: f) }
            if let l = lpf, Int(l.type) < typeNames.count { db += crossoverDb(l, typeName: typeNames[Int(l.type)], high: false, at: f) }
            return db
        }
    }

    public static func logFrequencies(count: Int = 256, from lo: Double = 20, to hi: Double = 20_000) -> [Double] {
        (0 ..< count).map { lo * pow(hi / lo, Double($0) / Double(count - 1)) }
    }
}

/// Bass / Mid / Treble boost (the device's BOOSTER module). The Windows app and its database only carry the
/// gain, so these shapes are an assumption: a 100 Hz low shelf, a 1 kHz peak (Q 0.7) and an 8 kHz high shelf,
/// the usual car-audio tone controls. Used only to shade where each boost acts on the EQ graph.
public enum ToneControl: String, CaseIterable, Sendable {
    case bass = "Bass", mid = "Mid", treble = "Treble"

    public var nominalHz: Double { switch self { case .bass: 100; case .mid: 1000; case .treble: 8000 } }
    /// The span the graph labels as this control's region.
    public var span: ClosedRange<Double> { switch self { case .bass: 20 ... 250; case .mid: 250 ... 4000; case .treble: 4000 ... 20000 } }

    public func db(gain: Double, at f: Double) -> Double {
        guard abs(gain) > 0.001 else { return 0 }
        let fs = FilterResponse.sampleRate
        let A = pow(10, gain / 40)
        let w0 = 2 * Double.pi * nominalHz / fs
        let cw = cos(w0), sw = sin(w0)
        let b: (Double, Double, Double), a: (Double, Double, Double)
        switch self {
        case .mid:
            let alpha = sw / (2 * 0.7)
            b = (1 + alpha * A, -2 * cw, 1 - alpha * A)
            a = (1 + alpha / A, -2 * cw, 1 - alpha / A)
        case .bass, .treble:
            let alpha = sw / 2 * sqrt(2.0)            // shelf slope S = 1
            let k = 2 * sqrt(A) * alpha
            if self == .bass {
                b = (A * ((A + 1) - (A - 1) * cw + k), 2 * A * ((A - 1) - (A + 1) * cw), A * ((A + 1) - (A - 1) * cw - k))
                a = ((A + 1) + (A - 1) * cw + k, -2 * ((A - 1) + (A + 1) * cw), (A + 1) + (A - 1) * cw - k)
            } else {
                b = (A * ((A + 1) + (A - 1) * cw + k), -2 * A * ((A - 1) + (A + 1) * cw), A * ((A + 1) + (A - 1) * cw - k))
                a = ((A + 1) - (A - 1) * cw + k, 2 * ((A - 1) - (A + 1) * cw), (A + 1) - (A - 1) * cw - k)
            }
        }
        let w = 2 * Double.pi * f / fs
        func mag2(_ c: (Double, Double, Double)) -> Double {
            let re = c.0 + c.1 * cos(w) + c.2 * cos(2 * w)
            let im = -(c.1 * sin(w) + c.2 * sin(2 * w))
            return re * re + im * im
        }
        return 10 * log10(mag2(b) / mag2(a))
    }
}

/// Band groups for labelling the parametric EQ, by a band's centre frequency.
public enum EqRegion: String, CaseIterable, Sendable {
    case sub = "Subwoofer", midBass = "Mid-bass", mid = "Mid", midHigh = "Mid-high", treble = "Treble"

    public static func of(_ hz: Double) -> EqRegion {
        switch hz {
        case ..<80: return .sub
        case ..<300: return .midBass
        case ..<2500: return .mid
        case ..<6000: return .midHigh
        default: return .treble
        }
    }
    public var range: String {
        switch self {
        case .sub: return "< 80 Hz"
        case .midBass: return "80–300 Hz"
        case .mid: return "300 Hz–2.5 kHz"
        case .midHigh: return "2.5–6 kHz"
        case .treble: return "> 6 kHz"
        }
    }
}
