import Foundation

// Per-model address map and parameter ranges, from the Windows app's database.dll
// (exported to CSV: ModIndex, Param, DevList). See PROTOCOL.md §5.

public struct ModuleAddress: Equatable, Sendable {
    public var module: String      // GAIN, DELAY, PEQ, HPF, ...
    public var channel: String     // Out0, In, Main, Treble, ...
    public var mdindex: UInt16
    public var band: Int           // xh (PEQ band number)
    public var funget: UInt8       // 5 = DSP module, 18 = MCU module
}

public struct ParamSpec: Equatable, Sendable {
    public var module: String, name: String, chntype: String
    public var datatype: String, unit: String
    public var min: Double?, max: Double?, step: Double?
    public var defaults: [String]
    public var enumNames: [String]     // fixedval before '|', e.g. ButterWorth_24dB/Oct
    public var remark: String

    public func clamp(_ v: Double) -> Double {
        var x = v
        if let lo = min { x = Swift.max(x, lo) }
        if let hi = max { x = Swift.min(x, hi) }
        return x
    }
    public func defaultValue(at i: Int) -> String? {
        guard !defaults.isEmpty else { return nil }
        return i < defaults.count ? defaults[i] : defaults.last
    }
}

public struct ModelDefinition: Sendable {
    public var proId: UInt8
    public var name: String
    public var modules: [ModuleAddress]
    public var params: [ParamSpec]

    public func addresses(_ module: String) -> [ModuleAddress] { modules.filter { $0.module == module } }
    public func address(_ module: String, channel: String, band: Int = 0) -> ModuleAddress? {
        modules.first { $0.module == module && $0.channel == channel && $0.band == band }
    }
    public func has(_ module: String) -> Bool { modules.contains { $0.module == module } }

    public func param(_ module: String, _ name: String, chntype: String? = nil) -> ParamSpec? {
        let c = params.filter { $0.module == module && $0.name == name }
        if let chntype, let m = c.first(where: { $0.chntype == chntype }) { return m }
        return c.first(where: { $0.chntype == "Out" }) ?? c.first
    }

    /// Output channels Out0…OutN-1, from the GAIN rows.
    public var outputs: [String] {
        addresses("GAIN").map(\.channel).filter { $0.hasPrefix("Out") }.sorted { channelNumber($0) < channelNumber($1) }
    }
    public var outputCount: Int { outputs.count }
    public func peqBands(_ channel: String) -> [ModuleAddress] {
        addresses("PEQ").filter { $0.channel == channel }.sorted { $0.band < $1.band }
    }
    /// HPF/LPF type names (index = wire value), e.g. ["ButterWorth_06dB/Oct", ...].
    public var crossoverTypeNames: [String] { param("HPF", "Type")?.enumNames ?? [] }

    /// Number of mixer inputs shown by the Windows app (Frm006: showNum = 4, or 6 for ProId 144).
    public var mixerInputCount: Int { proId == 144 ? 6 : 4 }
}

func channelNumber(_ s: String) -> Int { Int(s.drop { !$0.isNumber }) ?? 0 }

public final class ModelCatalog: @unchecked Sendable {
    public let models: [UInt8: ModelDefinition]

    public static let shared: ModelCatalog = {
        do { return try ModelCatalog(bundle: .module) } catch { fatalError("Model tables missing from bundle: \(error)") }
    }()

    /// Where the Windows app's controls use other limits than its database, the controls win: they decide what the
    /// app can send. EQ faders are ±15 dB (`Frm002.InilitEqControl`; the table says ±6, and tunes saved by the app
    /// do go past 6). Output and master faders stop at +6 dB (`Frm001`; the table says +15). A cleared speaker type is
    /// saved as site, side and speaker 0 (`Frm001`), below the table's minimum side of 1.
    static let controlLimits: [String: ClosedRange<Double>] = ["PEQ.Gain": -15 ... 15, "GAIN.Gain": -60 ... 6, "MCUGAIN.Gain": -60 ... 6, "OUTMODE.Side": 0 ... 3]

    public init(models: [UInt8: ModelDefinition]) { self.models = models }

    public convenience init(bundle: Bundle) throws {
        func load(_ name: String) throws -> [[String: String]] {
            guard let url = bundle.url(forResource: name, withExtension: "csv") else { throw CocoaError(.fileNoSuchFile) }
            return CSV.dictionaries(try String(contentsOf: url, encoding: .utf8))
        }
        try self.init(devList: load("DevList"), modIndex: load("ModIndex"), param: load("Param"))
    }

    public convenience init(devList: [[String: String]], modIndex: [[String: String]], param: [[String: String]]) {
        var models: [UInt8: ModelDefinition] = [:]
        for d in devList where (d["isuse"] ?? "T") == "T" {
            guard let pid = UInt8(d["proId"] ?? "") else { continue }
            let mods = modIndex.filter { $0["proid"] == String(pid) }.compactMap { r -> ModuleAddress? in
                guard let m = r["module"], let i = UInt16(r["mdindex"] ?? ""), let f = UInt8(r["funget"] ?? "") else { return nil }
                return ModuleAddress(module: m, channel: r["channel"] ?? "", mdindex: i, band: Int(r["xh"] ?? "") ?? 0, funget: f)
            }
            let ps = param.filter { $0["proid"] == String(pid) }.map { r -> ParamSpec in
                let limits = Self.controlLimits["\(r["module"] ?? "").\(r["parmname"] ?? "")"]
                let fixed = (r["fixedval"] ?? "").replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "")
                let names = fixed.split(separator: "|", maxSplits: 1).first.map { $0.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) } } ?? []
                return ParamSpec(module: r["module"] ?? "", name: r["parmname"] ?? "", chntype: r["chntype"] ?? "",
                                 datatype: r["datatype"] ?? "", unit: r["unit"] ?? "",
                                 min: limits?.lowerBound ?? Double(r["minvalue"] ?? ""), max: limits?.upperBound ?? Double(r["maxvalue"] ?? ""), step: Double(r["step"] ?? ""),
                                 defaults: (r["defvalue"] ?? "").split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) },
                                 enumNames: fixed.contains("|") ? names : [], remark: r["rem"] ?? "")
            }
            // Two rows share the name F8BS (ProId 28 and 143); keep the ProId in the name to tell them apart.
            models[pid] = ModelDefinition(proId: pid, name: d["devname"] ?? "ProId \(pid)", modules: mods, params: ps)
        }
        self.init(models: models)
    }

    public func model(_ proId: UInt8) -> ModelDefinition? { models[proId] }
}

/// Minimal RFC 4180 reader (mdb-export output: quoted fields, doubled quotes, embedded newlines).
public enum CSV {
    public static func rows(_ text: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = ""
        var inQuotes = false
        var it = Array(text.unicodeScalars).makeIterator()
        var pending: Unicode.Scalar? = nil
        func next() -> Unicode.Scalar? { if let p = pending { pending = nil; return p }; return it.next() }
        while let c = next() {
            if inQuotes {
                if c == "\"" {
                    if let n = next() { if n == "\"" { field.unicodeScalars.append("\"") } else { inQuotes = false; pending = n } } else { inQuotes = false }
                } else { field.unicodeScalars.append(c) }
            } else {
                switch c {
                case "\"": inQuotes = true
                case ",": row.append(field); field = ""
                case "\n": row.append(field); field = ""; rows.append(row); row = []
                case "\r": break
                default: field.unicodeScalars.append(c)
                }
            }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }

    public static func dictionaries(_ text: String) -> [[String: String]] {
        let r = rows(text)
        guard let header = r.first else { return [] }
        return r.dropFirst().map { vals in
            var d: [String: String] = [:]
            for (i, h) in header.enumerated() where i < vals.count { d[h] = vals[i] }
            return d
        }
    }
}

// MARK: - Speaker / position labels (AppCommon.SetOutName, English strings from SysLang L003)

public enum OutputLabels {
    public static let site: [UInt8: String] = [0: "F", 1: "R", 2: "C"]
    public static let side: [UInt8: String] = [1: "L", 2: "R"]
    public static let speaker: [UInt8: String] = [0: "OFF", 1: "Woofer", 2: "Mid", 3: "MidBass", 4: "Tweeter", 6: "Mid-Hi", 7: "Full", 8: "SW"]

    public static func name(_ m: OutputModeValue) -> String {
        if m.speaker == 0 { return "OFF" }
        let pos = (site[m.site] ?? "") + (side[m.side] ?? "")
        let spk = speaker[m.speaker] ?? "Spk \(m.speaker)"
        return pos.isEmpty ? spk : "\(pos) \(spk)"
    }

    /// Short form for narrow channel strips: "FL TW", "RR WF".
    public static func shortName(_ m: OutputModeValue) -> String {
        if m.speaker == 0 { return "OFF" }
        let pos = (site[m.site] ?? "") + (side[m.side] ?? "")
        let short: [UInt8: String] = [1: "WF", 2: "Mid", 3: "MB", 4: "TW", 6: "MH", 7: "Full", 8: "SW"]
        let spk = short[m.speaker] ?? "\(m.speaker)"
        return pos.isEmpty ? spk : "\(pos) \(spk)"
    }
}
