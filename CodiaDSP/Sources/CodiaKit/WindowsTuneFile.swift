import Foundation

/// The Windows app's tune file: `*.C6BSSet` and friends (`FrmMain.ts_Save_Click`, a `DevFactory` object), and
/// `*.C6BSSets`, the same thing holding every preset. PROTOCOL.md §9.
enum WindowsTuneFile {
    static let library = "DevOpt, Version=1.0.0.0, Culture=neutral, PublicKeyToken=null"

    // MARK: Reading

    static func read(_ data: [UInt8], catalog: ModelCatalog) throws -> TuneFile {
        let doc: NrbfDocument
        do { doc = try NrbfDocument(data) } catch NrbfError.malformed(let why) { throw TuneFileError.damaged(why) }
        let f = try Fields(doc, .ref(doc.root), type: "DevFactory")
        let proId = try f.int("ProId")
        guard let id = UInt8(exactly: proId), let m = catalog.model(id) else { throw TuneFileError.unknownModel(Int(clamping: proId)) }

        var shared = DeviceState()
        if let mcu = try f.object("McuPreset", type: "McuPreset") { try readMcu(mcu, m, into: &shared) }
        let names = try f.texts("PresetNames")
        let current = (try? f.int("CurrentPreset")) ?? 0
        var tunes: [TuneFile.Tune] = []
        for (i, item) in try f.list("Presets").enumerated() where item != .null {
            var s = shared
            try readPreset(try Fields(doc, item, type: "DevArchive"), m, into: &s)
            let name = names.indices.contains(i) ? (names[i] ?? "").trimmingCharacters(in: .whitespaces.union(.controlCharacters)) : ""
            let title = i == 0 ? "Settings in use" : "Preset \(i)" + (name.isEmpty || name == String(i) ? "" : ": \(name)")
            tunes.append(TuneFile.Tune(name: title + (i > 0 && Int64(i) == current ? " (loaded)" : ""), state: s))
        }
        guard !tunes.isEmpty else { throw TuneFileError.damaged("it holds no tune") }
        return TuneFile(source: .windows, proId: id, modelName: m.name, tunes: tunes)
    }

    /// Finds the setting an entry belongs to by its module index, the number the DSP itself uses.
    private static func each(_ f: Fields, _ list: String, _ module: String, _ m: ModelDefinition, _ body: (ModuleAddress, Fields) throws -> Void) throws {
        for item in try f.list(list) where item != .null {
            let e = try Fields(f.doc, item)
            let index = try e.int("Index")
            guard let a = m.modules.first(where: { $0.module == module && Int64($0.mdindex) == index }) else {
                throw TuneFileError.damaged("\(module) \(index) doesn't exist on a \(m.name)")
            }
            try body(a, e)
        }
    }

    private static func readPreset(_ f: Fields, _ m: ModelDefinition, into s: inout DeviceState) throws {
        try each(f, "OutGainList", "GAIN", m) { a, e in s.gains[a.channel] = try gain(e.child("_gain")) }
        try each(f, "OutDelayList", "DELAY", m) { a, e in
            let d = try e.child("_delay")
            s.delays[a.channel] = DelayValue(ms: try d.float("Time"), bypass: try d.flag("Bypass"))
        }
        var peq: [String: [Int: PeqBand]] = [:]
        try each(f, "OutPeqList", "PEQ", m) { a, e in
            let p = try e.child("_peq")
            peq[a.channel, default: [:]][a.band] = PeqBand(fc: try p.number("Fc"), gainDb: try p.float("Gain"), q: try p.float("Q"),
                                                           type: try p.number("Type"), bypass: try p.flag("Bypass"))
        }
        for (ch, bands) in peq {
            let want = m.peqBands(ch).map(\.band)
            guard Set(want) == Set(bands.keys) else { throw TuneFileError.damaged("\(outputLabel(ch)) has \(bands.count) EQ bands, a \(m.name) has \(want.count)") }
            s.peq[ch] = want.compactMap { bands[$0] }
        }
        if m.has("DELAYMODE"), let d = try f.object("DelayMode") {
            let v = try d.child("rm")
            s.delayMode = DelayModeValue(mode: try v.number("Mode"), px: try v.number("PX"), py: try v.number("PY"))
        }
    }

    private static func readMcu(_ f: Fields, _ m: ModelDefinition, into s: inout DeviceState) throws {
        func crossover(_ e: Fields) throws -> CrossoverValue {
            let h = try e.child("_hlpf")
            return CrossoverValue(fc: try h.number("Fc"), type: try h.number("Type"), bypass: try h.flag("Bypass"))
        }
        try each(f, "HpfList", "HPF", m) { a, e in s.hpf[a.channel] = try crossover(e) }
        try each(f, "LpfList", "LPF", m) { a, e in s.lpf[a.channel] = try crossover(e) }
        try each(f, "McuGainList", "MCUGAIN", m) { _, e in s.master = try gain(e.child("_gain")) }
        try each(f, "BoosterList", "BOOSTER", m) { a, e in s.boosters[a.channel] = try e.child("_booster").float("Value") }
        try each(f, "NoiseGateList", "NG", m) { _, e in
            let g = try e.child("_rmsDrc")
            s.noiseGate = DynamicsValue(thresholdDb: try g.float("Thrd"), ratio: try g.float("Ratio"), hold: try g.number("Hold"),
                                        attack: try g.number("Attack"), release: try g.number("Release"), knee: try g.number("Knee"))
        }
        try each(f, "RemOutList", "REMOUT", m) { _, e in
            let r = try e.child("rm")
            s.remoteOut = RemoteOutValue(onMs: try r.number("TimeOn"), offMs: try r.number("TimeOff"))
        }
        try each(f, "OutModeList", "OUTMODE", m) { a, e in
            let o = try e.child("rm")
            s.outputModes[a.channel] = OutputModeValue(chn: try o.number("Chn"), site: try o.number("Site"), side: try o.number("Side"), speaker: try o.number("Speaker"))
        }
        // Models without these modules still have the entry in the file, with index 0. The Windows app skips it too.
        if m.has("AUXMODE"), let a = try f.object("AuxMd") { s.auxMode = try a.child("rm").number("Mode") }
        if m.has("IN_MODE"), let i = try f.object("InputMode") { s.inputMode = try i.child("_inputMode").number("Mode") }
        if m.has("MIXERS"), let x = try f.object("Mixs"), try x.int("Mindex") > 0 {
            let masks = try x.list("MixList").map { i -> UInt16 in
                guard case .int(let v) = i, let u = UInt16(exactly: v) else { throw TuneFileError.damaged("routing") }
                return u
            }
            guard masks.count >= m.outputCount else { throw TuneFileError.damaged("routing covers \(masks.count) outputs, a \(m.name) has \(m.outputCount)") }
            s.mixers = Array(masks.prefix(m.outputCount))
        }
    }

    private static func gain(_ g: Fields) throws -> GainValue {
        GainValue(db: try g.float("Value"), mute: try g.flag("Mute"), phaseNormal: try g.flag("Phase"))
    }

    /// One object's fields, with checked access.
    struct Fields {
        let doc: NrbfDocument
        private let type: String
        private let values: [String: NrbfDocument.Item]

        init(_ doc: NrbfDocument, _ item: NrbfDocument.Item, type want: String? = nil) throws {
            guard case .ref(let id) = item, case .object(let type, let values)? = doc.nodes[id] else { throw TuneFileError.damaged("a setting is missing") }
            if let want, type != "DevOpt.\(want)" { throw TuneFileError.notATune }
            self.doc = doc; self.type = type; self.values = values
        }
        private func bad(_ name: String) -> TuneFileError { .damaged("\(type) \(name)") }

        func int(_ name: String) throws -> Int64 {
            guard case .int(let v)? = values[name] else { throw bad(name) }
            return v
        }
        func number<T: FixedWidthInteger>(_ name: String) throws -> T {
            guard let v = T(exactly: try int(name)) else { throw bad(name) }
            return v
        }
        func flag(_ name: String) throws -> Bool { try int(name) != 0 }
        func float(_ name: String) throws -> Float {
            guard case .float(let v)? = values[name] else { throw bad(name) }
            return Float(v)
        }
        func child(_ name: String) throws -> Fields {
            guard let v = values[name] else { throw bad(name) }
            return try Fields(doc, v)
        }
        func object(_ name: String, type: String? = nil) throws -> Fields? {
            guard let v = values[name], v != .null else { return nil }
            return try Fields(doc, v, type: type)
        }
        /// An absent or empty list reads as no items.
        func list(_ name: String) throws -> [NrbfDocument.Item] {
            guard let v = values[name], v != .null else { return [] }
            guard case .ref(let id) = v, case .array(_, let items)? = doc.nodes[id] else { throw bad(name) }
            return items
        }
        func texts(_ name: String) throws -> [String?] {
            try list(name).map { if case .ref(let id) = $0, case .string(let s)? = doc.nodes[id] { return s } else { return nil } }
        }
    }

    // MARK: Writing

    /// The bytes the Windows app's "Save" would write for this tune.
    static func write(_ s: DeviceState, _ m: ModelDefinition) throws -> Data {
        typealias V = NrbfWriter.Value
        func need<T>(_ v: T?, _ what: String) throws -> T {
            guard let v else { throw TuneFileError.incomplete(what) }
            return v
        }
        func dsp(_ cls: String, _ index: UInt16, _ v: V) -> V { .object("DevOpt.\(cls)", [v, .u16(index), .u8(0), .u8(0)]) }
        let mcu = dsp      // McuModule has the same shape: index and two spare bytes
        func bit(_ b: Bool) -> V { .u8(b ? 1 : 0) }
        func list(_ cls: String, _ items: [V]) -> V { .objects("DevOpt.\(cls)", lengths: [items.count], items) }
        func gain(_ g: GainValue) -> V { .object("DevOpt.Gain", [.f32(g.db), bit(g.mute), bit(g.phaseNormal), .u8(0), .u8(0)]) }
        func crossover(_ module: String, _ values: [String: CrossoverValue]) throws -> V {
            list("ProHlpf", try m.addresses(module).map { a in
                let x = try need(values[a.channel], "\(outputLabel(a.channel)) \(module)")
                return mcu("ProHlpf", a.mdindex, .object("DevOpt.Hlpf", [.u32(x.fc), .u8(x.type), bit(x.bypass), .u8(0), .u8(0)]))
            })
        }

        let width = m.outputs.first.map { m.peqBands($0).count } ?? 0
        var peq: [V] = []
        for ch in m.outputs {
            let addresses = m.peqBands(ch), bands = s.peq[ch] ?? []
            guard bands.count == addresses.count, bands.count <= width else { throw TuneFileError.incomplete("\(outputLabel(ch)) EQ") }
            for (a, b) in zip(addresses, bands) {
                peq.append(dsp("ProPeq", a.mdindex, .object("DevOpt.Peq", [.u32(b.fc), .f32(b.gainDb), .f32(b.q), .u8(b.type), bit(b.bypass), .u8(0), .u8(0)])))
            }
            peq.append(contentsOf: repeatElement(.null, count: width - bands.count))
        }
        let delayMode: V = try .object("DevOpt.ProDelayMd", {
            let d = try need(s.delayMode, "delay mode")
            return [.object("DevOpt.DelayMd", [.u32(d.mode), .i16(d.px), .i16(d.py)]), .u16(m.addresses("DELAYMODE").first?.mdindex ?? 0), .u8(0), .u8(0)]
        }())
        let preset: V = .object("DevOpt.DevArchive", [
            list("ProDelay", []),
            list("ProDelay", try m.addresses("DELAY").map { a in
                let d = try need(s.delays[a.channel], "\(outputLabel(a.channel)) delay")
                return dsp("ProDelay", a.mdindex, .object("DevOpt.Delay", [.f32(d.ms), bit(d.bypass), .u8(0), .u8(0), .u8(0)]))
            }),
            list("ProGain", []),
            list("ProGain", try m.addresses("GAIN").map { a in dsp("ProGain", a.mdindex, gain(try need(s.gains[a.channel], "\(outputLabel(a.channel)) level"))) }),
            .null, .null, .null,
            list("ProMixer", []),
            .null, .null,
            list("ProRmsDrc", []), list("ProBypass", []), list("ProPeakDrc", []), list("ProBypass", []),
            .null, .null,
            .objects("DevOpt.ProPeq", lengths: [0, 0], []), .i32(0),
            .objects("DevOpt.ProPeq", lengths: [m.outputCount, width], peq), .i32(0),
            .null, .null, .null, .u8(0), .null, .null, .null, .null,
            dsp("ProInSrc", 0, .object("DevOpt.InSrc", [.u32(0)])),
            .null, .null, .null, .null, .null,
            delayMode,
        ])

        let mixer = m.addresses("MIXERS").first
        let master = try need(s.master, "master volume"), ng = try need(s.noiseGate, "noise gate"), rem = try need(s.remoteOut, "remote out")
        let mcuPreset: V = .object("DevOpt.McuPreset", [
            try crossover("HPF", s.hpf),
            try crossover("LPF", s.lpf),
            mcu("ProAuxMd", m.addresses("AUXMODE").first?.mdindex ?? 0, .object("DevOpt.AuxMd", [.u32(s.auxMode ?? 0)])),
            mcu("ProInputMode", m.addresses("IN_MODE").first?.mdindex ?? 0, .object("DevOpt.InputMode", [.u32(s.inputMode ?? 0)])),
            list("ProMcuGain", m.addresses("MCUGAIN").map { mcu("ProMcuGain", $0.mdindex, gain(master)) }),
            list("ProRemOut", m.addresses("REMOUT").map { mcu("ProRemOut", $0.mdindex, .object("DevOpt.RemOut", [.u16(rem.onMs), .u16(rem.offMs)])) }),
            list("ProMcuNg", m.addresses("NG").map {
                mcu("ProMcuNg", $0.mdindex, .object("DevOpt.RmsDrc", [.f32(ng.thresholdDb), .f32(ng.ratio), .u32(ng.hold), .u32(ng.attack), .u32(ng.release), .u32(ng.knee)]))
            }),
            list("ProBooster", try m.addresses("BOOSTER").map { a in
                dsp("ProBooster", a.mdindex, .object("DevOpt.Booster", [.f32(try need(s.boosters[a.channel], "\(a.channel) boost"))]))
            }),
            .object("DevOpt.ProMixers", [.u8(UInt8(mixer?.mdindex ?? 0)), .u8(0), .u8(0), .u8(0), mixer == nil ? .null : .u16s(try need(s.mixers, "routing"))]),
            list("ProOutMd", try m.addresses("OUTMODE").map { a in
                let o = try need(s.outputModes[a.channel], "\(outputLabel(a.channel)) speaker type")
                return mcu("ProOutMd", a.mdindex, .object("DevOpt.OutMd", [.u8(o.chn), .u8(o.site), .u8(o.side), .u8(o.speaker)]))
            }),
        ])
        var out = NrbfWriter.encode(.object("DevOpt.DevFactory", [
            list("DevArchive", [preset]), .texts([m.name]), .u32(0), .u32(0), .text(m.name), .u32(UInt32(m.proId)), mcuPreset,
        ]), library: library, layouts: layouts)
        // The Windows app writes its whole memory buffer, so the file is padded with zeros to a power of two.
        var size = 256
        while size < out.count { size *= 2 }
        out.append(contentsOf: repeatElement(0, count: size - out.count))
        return Data(out)
    }

    /// Field names and types of the saved classes, in the order the Windows app writes them.
    /// `Name` stands for the compiler's `<Name>k__BackingField`, `Dev+`/`Mcu+` for a field of that base class, `=name` for a literal name.
    private static let layouts: [String: [(name: String, type: NrbfWriter.MemberType)]] = {
        let dev = " Dev+Index:u16 Dev+Pindex:u8 Dev+Unused1:u8", mcu = " Mcu+Index:u16 Mcu+Unused1:u8 Mcu+Unused2:u8"
        let text = [
            "DevFactory": "Presets:DevArchive[] PresetNames:text[] CurrentPreset:u32 BootPreset:u32 DevUint:text ProId:u32 McuPreset:McuPreset",
            "McuPreset": "HpfList:ProHlpf[] LpfList:ProHlpf[] AuxMd:ProAuxMd InputMode:ProInputMode McuGainList:ProMcuGain[] RemOutList:ProRemOut[] NoiseGateList:ProMcuNg[] BoosterList:ProBooster[] Mixs:ProMixers OutModeList:ProOutMd[]",
            "DevArchive": """
            InDelayList:ProDelay[] OutDelayList:ProDelay[] InGainList:ProGain[] OutGainList:ProGain[] HpfList:ProHlpf[] LpfList:ProHlpf[] \
            MixerNameList:text[] MixerList:ProMixer[] NoiseGateList:ProRmsDrc[] NgBypassList:ProBypass[] CompList:ProRmsDrc[] CompBypassList:ProBypass[] \
            ClipList:ProPeakDrc[] ClipBypassList:ProBypass[] InputMode:ProInputMode InputModeNameList:text[] InPeqList:ProPeq[,] InPeqCount:i32 \
            OutPeqList:ProPeq[,] OutPeqCount:i32 InputList:text[] OutputList:text[] RouteList:text[] PresetIndex:u8 DevSineWave:ProSineWave \
            DevPinkNoise:ProPinkNoise DevWhiteNoise:ProWhiteNoise RouteMode:ProRouteMode InSrc:ProInSrc InSrcMix:ProInSrcMix OutModeList:ProOutMd[] \
            HiLevelMode:ProHiLevel AuxMd:ProAuxMd SPDIFMd:ProSpdifMd DelayMode:ProDelayMd
            """,
            "ProDelay": "=_delay:Delay" + dev, "ProGain": "=_gain:Gain" + dev, "ProPeq": "=_peq:Peq" + dev,
            "ProBooster": "=_booster:Booster" + dev, "ProInSrc": "=rm:InSrc" + dev, "ProDelayMd": "=rm:DelayMd" + dev,
            "ProHlpf": "=_hlpf:Hlpf" + mcu, "ProMcuGain": "=_gain:Gain" + mcu, "ProRemOut": "=rm:RemOut" + mcu, "ProMcuNg": "=_rmsDrc:RmsDrc" + mcu,
            "ProOutMd": "=rm:OutMd" + mcu, "ProAuxMd": "=rm:AuxMd" + mcu, "ProInputMode": "=_inputMode:InputMode" + mcu,
            "ProMixers": "Mindex:u8 Unused1:u8 Unused2:u8 Unused3:u8 MixList:u16[]",
            "Delay": "Time:f32 Bypass:u8 Unused1:u8 Unused2:u8 Unused3:u8", "Gain": "Value:f32 Mute:u8 Phase:u8 Unused1:u8 Unused2:u8",
            "Peq": "Fc:u32 Gain:f32 Q:f32 Type:u8 Bypass:u8 Unused1:u8 Unused2:u8", "Hlpf": "Fc:u32 Type:u8 Bypass:u8 Unused1:u8 Unused2:u8",
            "Booster": "Value:f32", "InSrc": "Mode:u32", "DelayMd": "Mode:u32 PX:i16 PY:i16", "RemOut": "TimeOn:u16 TimeOff:u16",
            "RmsDrc": "Thrd:f32 Ratio:f32 Hold:u32 Attack:u32 Release:u32 Knee:u32", "OutMd": "Chn:u8 Site:u8 Side:u8 Speaker:u8",
            "AuxMd": "Mode:u32", "InputMode": "Mode:u32",
        ]
        let codes: [String: UInt8] = ["u8": 2, "i16": 7, "i32": 8, "f32": 11, "u16": 14, "u32": 15]
        var out: [String: [(name: String, type: NrbfWriter.MemberType)]] = [:]
        for (cls, fields) in text {
            out["DevOpt.\(cls)"] = fields.split(separator: " ").map { f in
                let p = f.split(separator: ":").map(String.init)
                let name: String
                if p[0].hasPrefix("=") { name = String(p[0].dropFirst()) }
                else if p[0].contains("+") { let q = p[0].split(separator: "+"); name = "\(q[0])Module+<\(q[1])>k__BackingField" }
                else { name = "<\(p[0])>k__BackingField" }
                switch p[1] {
                case "text": return (name, .text)
                case "text[]": return (name, .texts)
                case "u16[]": return (name, .primitives(14))
                default: return (name, codes[p[1]].map { .primitive($0) } ?? .type("DevOpt.\(p[1])"))
                }
            }
        }
        return out
    }()
}
