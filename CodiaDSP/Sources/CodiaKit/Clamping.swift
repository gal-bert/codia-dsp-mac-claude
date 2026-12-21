import Foundation

// Every value that goes to the device passes through these, using the ranges in the model's Param table.

public extension ModelDefinition {
    private func c(_ module: String, _ name: String, _ v: Double, chn: String? = nil) -> Double {
        param(module, name, chntype: chn)?.clamp(v) ?? v
    }
    private func snap(_ v: Double, step: Double?) -> Double {
        guard let step, step > 0 else { return v }
        return (v / step).rounded() * step
    }

    func clamped(gain v: GainValue, module: String = "GAIN") -> GainValue {
        GainValue(db: Float(c(module, "Gain", snap(Double(v.db), step: 0.1))), mute: v.mute, phaseNormal: v.phaseNormal)
    }
    func clamped(delay v: DelayValue) -> DelayValue {
        DelayValue(ms: Float(c("DELAY", "Time", Double(v.ms))), bypass: v.bypass)
    }
    func clamped(peq b: PeqBand) -> PeqBand {
        PeqBand(fc: UInt32(c("PEQ", "Fc", Double(b.fc)).rounded()),
                gainDb: Float(c("PEQ", "Gain", snap(Double(b.gainDb), step: 0.1))),
                q: Float(c("PEQ", "Q", Double(b.q))),
                type: 0,   // peaking only, as the Windows app
                bypass: b.bypass)
    }
    func clamped(crossover x: CrossoverValue, high: Bool) -> CrossoverValue {
        let module = high ? "HPF" : "LPF"
        let maxType = max(0, crossoverTypeNames.count - 1)
        return CrossoverValue(fc: UInt32(c(module, "Fc", Double(x.fc)).rounded()), type: min(x.type, UInt8(maxType)), bypass: x.bypass)
    }
    func clamped(noiseGate g: DynamicsValue) -> DynamicsValue {
        DynamicsValue(thresholdDb: Float(c("NG", "Thrd", Double(g.thresholdDb), chn: "In")),
                      ratio: Float(c("NG", "Ratio", Double(g.ratio), chn: "In")),
                      hold: UInt32(c("NG", "Hold", Double(g.hold), chn: "In")),
                      attack: UInt32(c("NG", "Attack", Double(g.attack), chn: "In")),
                      release: UInt32(c("NG", "Release", Double(g.release), chn: "In")),
                      knee: UInt32(c("NG", "Knee", Double(g.knee), chn: "In")))
    }
    /// The Windows app only offers whole dB here (database step 1); this app allows 0.1 dB inside the same range.
    /// The value is sent as a float either way. Whether the DSP honours fractions is not yet verified on hardware.
    func clamped(booster db: Float) -> Float { Float((c("BOOSTER", "Gain", Double(db)) * 10).rounded() / 10) }
    func clamped(remoteOut r: RemoteOutValue) -> RemoteOutValue {
        RemoteOutValue(onMs: UInt16(c("REMOUT", "TimeOn", Double(r.onMs))), offMs: UInt16(c("REMOUT", "TimeOff", Double(r.offMs))))
    }
    func clamped(outputMode o: OutputModeValue) -> OutputModeValue {
        OutputModeValue(chn: o.chn, site: UInt8(c("OUTMODE", "Site", Double(o.site))), side: UInt8(c("OUTMODE", "Side", Double(o.side))),
                        speaker: UInt8(c("OUTMODE", "Speaker", Double(o.speaker))))
    }
    func clamped(mixers masks: [UInt16]) -> [UInt16] {
        let allowed: UInt16 = UInt16((1 << mixerInputCount) - 1)
        return masks.prefix(outputCount).map { $0 & allowed }
    }
}
