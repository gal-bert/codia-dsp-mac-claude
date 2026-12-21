import Foundation

/// Everything the app knows about the tune on the device. Channel keys are the database names (Out0…, Treble/Mid/Bass).
public struct DeviceState: Codable, Equatable, Sendable {
    public var info: DeviceInfo?
    public var presets: PresetInfo?
    public var presetNames: [Int: String] = [:]
    public var gains: [String: GainValue] = [:]
    public var delays: [String: DelayValue] = [:]
    public var peq: [String: [PeqBand]] = [:]
    public var hpf: [String: CrossoverValue] = [:]
    public var lpf: [String: CrossoverValue] = [:]
    public var master: GainValue?
    public var boosters: [String: Float] = [:]
    public var noiseGate: DynamicsValue?
    public var remoteOut: RemoteOutValue?
    public var outputModes: [String: OutputModeValue] = [:]
    public var auxMode: UInt32?
    public var inputMode: UInt32?
    public var mixers: [UInt16]?
    public var delayMode: DelayModeValue?

    public init() {}

    /// Factory defaults from the model's Param table (what the Windows app shows before reading a device).
    public static func defaults(for m: ModelDefinition) -> DeviceState {
        var s = DeviceState()
        func d(_ module: String, _ name: String, _ i: Int = 0, chn: String? = nil) -> Double {
            Double(m.param(module, name, chntype: chn)?.defaultValue(at: i) ?? "") ?? 0
        }
        for (i, ch) in m.outputs.enumerated() {
            s.gains[ch] = GainValue(db: Float(d("GAIN", "Gain")), mute: d("GAIN", "Mute") != 0, phaseNormal: d("GAIN", "Phase") != 0)
            s.delays[ch] = DelayValue(ms: Float(d("DELAY", "Time")), bypass: d("DELAY", "Bypass") != 0)
            let fcs = m.param("PEQ", "Fc")?.defaults ?? []
            s.peq[ch] = m.peqBands(ch).map { a in
                PeqBand(fc: UInt32(fcs.indices.contains(a.band) ? fcs[a.band] : "1000") ?? 1000,
                        gainDb: Float(d("PEQ", "Gain")), q: Float(d("PEQ", "Q")), type: UInt8(d("PEQ", "Type")), bypass: d("PEQ", "Bypass") != 0)
            }
            if m.address("HPF", channel: ch) != nil {
                s.hpf[ch] = CrossoverValue(fc: UInt32(d("HPF", "Fc", i)), type: UInt8(d("HPF", "Type", i)), bypass: d("HPF", "Bypass", i) != 0)
            }
            if m.address("LPF", channel: ch) != nil {
                s.lpf[ch] = CrossoverValue(fc: UInt32(d("LPF", "Fc", i)), type: UInt8(d("LPF", "Type", i)), bypass: d("LPF", "Bypass", i) != 0)
            }
            if m.address("OUTMODE", channel: ch) != nil {
                s.outputModes[ch] = OutputModeValue(chn: UInt8(i), site: UInt8(d("OUTMODE", "Site", i)), side: UInt8(d("OUTMODE", "Side", i)), speaker: UInt8(d("OUTMODE", "Speaker", i)))
            }
        }
        if m.has("MCUGAIN") { s.master = GainValue(db: Float(d("MCUGAIN", "Gain")), mute: d("MCUGAIN", "Mute") != 0, phaseNormal: d("MCUGAIN", "Phase") != 0) }
        for b in m.addresses("BOOSTER") { s.boosters[b.channel] = Float(d("BOOSTER", "Gain")) }
        if m.has("NG") {
            s.noiseGate = DynamicsValue(thresholdDb: Float(d("NG", "Thrd", chn: "In")), ratio: Float(d("NG", "Ratio", chn: "In")), hold: UInt32(d("NG", "Hold", chn: "In")),
                                        attack: UInt32(d("NG", "Attack", chn: "In")), release: UInt32(d("NG", "Release", chn: "In")), knee: UInt32(d("NG", "Knee", chn: "In")))
        }
        if m.has("REMOUT") { s.remoteOut = RemoteOutValue(onMs: UInt16(d("REMOUT", "TimeOn")), offMs: UInt16(d("REMOUT", "TimeOff"))) }
        if m.has("AUXMODE") { s.auxMode = UInt32(d("AUXMODE", "Mode")) }
        if m.has("IN_MODE") { s.inputMode = UInt32(d("IN_MODE", "Mode")) }
        if m.has("MIXERS") { s.mixers = [UInt16](repeating: 0, count: m.outputCount) }
        if m.has("DELAYMODE") { s.delayMode = DelayModeValue(mode: UInt32(d("DELAYMODE", "Mode")), px: Int16(d("DELAYMODE", "PX")), py: Int16(d("DELAYMODE", "PY"))) }
        s.presetNames[1] = "Default"
        return s
    }
}

/// A saved copy of the device's tune (JSON). Written automatically before the first write of a session.
public struct DeviceSnapshot: Codable, Sendable {
    public var format = "codia-dsp-snapshot/1"
    public var proId: UInt8
    public var modelName: String
    public var takenAt: Date
    public var note: String
    public var state: DeviceState

    public init(proId: UInt8, modelName: String, takenAt: Date = Date(), note: String, state: DeviceState) {
        self.proId = proId; self.modelName = modelName; self.takenAt = takenAt; self.note = note; self.state = state
    }

    public func jsonData() throws -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601
        return try e.encode(self)
    }
    public static func load(_ data: Data) throws -> DeviceSnapshot {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        return try d.decode(DeviceSnapshot.self, from: data)
    }

    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CodiaDSP/Snapshots", isDirectory: true)
    }

    @discardableResult
    public func save(in dir: URL = DeviceSnapshot.defaultDirectory) throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let url = dir.appendingPathComponent("\(modelName)-\(f.string(from: takenAt)).json")
        try jsonData().write(to: url, options: .atomic)
        return url
    }
}

extension DeviceState {
    /// A plausible tune for demos and UI work (used by the app's simulator, never sent to hardware by itself):
    /// time alignment for a right-hand-drive driver's seat, crossovers by speaker type, a little EQ, and L/R input routing.
    /// Every value goes through the model's clamping, so it stays inside the ranges the Windows app allows.
    public static func demo(for m: ModelDefinition) -> DeviceState {
        var s = defaults(for: m)
        for ch in m.outputs {
            let mode = s.outputModes[ch]
            let speaker = mode?.speaker ?? 7
            let isSub = speaker == 8 || mode?.site == 3
            let isRear = mode?.site == 1
            let isLeft = mode?.side == 1
            let isNear = mode?.side == 2      // right-hand drive: right-side speakers are closest to the driver
            let isTweeter = speaker == 4

            // The farthest speaker (sub in the trunk) gets no delay; nearer ones wait for it.
            let ms: Float = isSub ? 0 : isRear ? (isNear ? 0.9 : 0.6) : (isNear ? 2.6 : 1.9) + (isTweeter ? 0.1 : 0)
            if s.delays[ch] != nil { s.delays[ch] = m.clamped(delay: DelayValue(ms: ms, bypass: false)) }

            if var g = s.gains[ch] { g.db = isSub ? 3 : isRear ? -4 : (isNear ? -1.5 : 0); s.gains[ch] = m.clamped(gain: g) }

            if var h = s.hpf[ch] {
                h.fc = isSub ? 25 : isTweeter ? 3500 : isRear ? 100 : 80
                h.bypass = false
                s.hpf[ch] = m.clamped(crossover: h, high: true)
            }
            if var l = s.lpf[ch] {
                l.fc = isSub ? 80 : 20000
                l.bypass = !isSub
                s.lpf[ch] = m.clamped(crossover: l, high: false)
            }

            if var bands = s.peq[ch] {
                for i in bands.indices {
                    let f = Double(bands[i].fc)
                    var g = 0.0
                    if isSub { g = f < 45 ? 3 : (f < 70 ? 1.5 : 0) }
                    else {
                        if f > 160 && f < 420 { g -= isNear ? 2.5 : 2 }      // cabin boom
                        if f > 2500 && f < 4200 { g -= 1.5 }                  // harshness
                        if f > 9000 { g += isRear ? -2 : 1 }                  // air
                    }
                    bands[i].gainDb = Float(g)
                    bands[i] = m.clamped(peq: bands[i])
                }
                s.peq[ch] = bands
            }
        }
        if var masks = s.mixers {
            for (o, ch) in m.outputs.enumerated() where masks.indices.contains(o) {
                switch s.outputModes[ch]?.side {
                case 1: masks[o] = 0b01
                case 2: masks[o] = 0b10
                default: masks[o] = 0b11
                }
            }
            s.mixers = m.clamped(mixers: masks)
        }
        if s.boosters["Bass"] != nil { s.boosters["Bass"] = m.clamped(booster: 2) }
        if s.boosters["Treble"] != nil { s.boosters["Treble"] = m.clamped(booster: 1) }
        return s
    }
}
