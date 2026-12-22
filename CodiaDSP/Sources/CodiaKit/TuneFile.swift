import Foundation

public enum TuneFileError: Error, LocalizedError, Equatable {
    case notATune
    case damaged(String)
    case unknownModel(Int)
    case wrongModel(file: String, device: String)
    case incomplete(String)

    public var errorDescription: String? {
        switch self {
        case .notATune: return "This isn't a Codia tune file. Choose a file saved by the Windows app (such as .C6BSSet) or exported from this app."
        case .damaged(let why): return "This tune file can't be read: \(why)."
        case .unknownModel(let p): return "This tune is for a model this app doesn't know (ProId \(p))."
        case .wrongModel(let f, let d): return "This tune is for a \(f), but the connected DSP is a \(d). Nothing was changed."
        case .incomplete(let what): return "The tune can't be exported because \(what) hasn't been read from the DSP."
        }
    }
}

/// A tune loaded from disk: the Windows app's own file, or this app's JSON.
public struct TuneFile: Sendable {
    public enum Source: Sendable { case windows, json }
    public struct Tune: Sendable { public var name: String; public var state: DeviceState }

    public var source: Source
    public var proId: UInt8
    public var modelName: String
    /// One tune, except for a Windows "save all" file, which holds every preset.
    public var tunes: [Tune]

    /// Extension the Windows app uses for a single tune of this model, for example `C6BSSet`.
    public static func windowsExtension(_ m: ModelDefinition) -> String { "\(m.name)Set" }

    public static func load(_ data: Data, catalog: ModelCatalog = .shared) throws -> TuneFile {
        guard data.count <= 8 << 20, let first = data.first else { throw TuneFileError.notATune }
        let file: TuneFile
        if first == 0 {
            file = try WindowsTuneFile.read([UInt8](data), catalog: catalog)
        } else {
            guard let snap = try? DeviceSnapshot.load(data), snap.format.hasPrefix("codia-dsp-snapshot/") else { throw TuneFileError.notATune }
            guard let m = catalog.model(snap.proId) else { throw TuneFileError.unknownModel(Int(snap.proId)) }
            file = TuneFile(source: .json, proId: snap.proId, modelName: m.name, tunes: [Tune(name: "Settings in use", state: snap.state)])
        }
        guard let m = catalog.model(file.proId) else { throw TuneFileError.unknownModel(Int(file.proId)) }
        for t in file.tunes { try t.state.validate(for: m) }
        return file
    }

    /// A file the Windows app can open.
    public static func windowsData(_ s: DeviceState, model: ModelDefinition) throws -> Data { try WindowsTuneFile.write(s, model) }

    /// This app's JSON, without the device's serial number so it can be shared.
    public static func jsonData(_ s: DeviceState, model: ModelDefinition, date: Date = Date()) throws -> Data {
        var t = s
        t.info = nil
        return try DeviceSnapshot(proId: model.proId, modelName: model.name, takenAt: date, note: "Exported from CodiaDSP", state: t).jsonData()
    }
}

func outputLabel(_ ch: String) -> String { ch.hasPrefix("Out") ? "CH\(channelNumber(ch) + 1)" : ch }

extension DeviceState {
    /// Rejects a tune whose shape doesn't fit the model or that holds numbers that aren't numbers.
    func validate(for m: ModelDefinition) throws {
        let outs = Set(m.outputs)
        for ch in Set(gains.keys).union(delays.keys).union(peq.keys).union(hpf.keys).union(lpf.keys).union(outputModes.keys) where !outs.contains(ch) {
            throw TuneFileError.damaged("\(ch) doesn't exist on a \(m.name)")
        }
        for (ch, b) in peq where b.count != m.peqBands(ch).count {
            throw TuneFileError.damaged("\(outputLabel(ch)) has \(b.count) EQ bands, a \(m.name) has \(m.peqBands(ch).count)")
        }
        if let x = mixers, x.count != m.outputCount { throw TuneFileError.damaged("routing covers \(x.count) outputs, a \(m.name) has \(m.outputCount)") }
        var numbers = gains.values.map(\.db) + delays.values.map(\.ms) + boosters.values
        numbers += peq.values.flatMap { $0.flatMap { [$0.gainDb, $0.q] } }
        numbers += [master?.db, noiseGate?.thresholdDb, noiseGate?.ratio].compactMap { $0 }
        guard numbers.allSatisfy(\.isFinite) else { throw TuneFileError.damaged("a value isn't a number") }
    }
}

public extension ModelDefinition {
    /// The tune with every value inside this model's ranges, and a description of each value that had to move.
    func clamped(tune s: DeviceState) -> (state: DeviceState, adjusted: [String]) {
        var t = s
        for (ch, v) in s.gains { t.gains[ch] = clamped(gain: v) }
        for (ch, v) in s.delays { t.delays[ch] = clamped(delay: v) }
        for (ch, v) in s.peq { t.peq[ch] = v.map { clamped(peq: $0) } }
        for (ch, v) in s.hpf { t.hpf[ch] = clamped(crossover: v, high: true) }
        for (ch, v) in s.lpf { t.lpf[ch] = clamped(crossover: v, high: false) }
        for (ch, v) in s.outputModes { t.outputModes[ch] = clamped(outputMode: v) }
        for (n, v) in s.boosters { t.boosters[n] = clamped(booster: v) }
        t.master = s.master.map { clamped(gain: $0, module: "MCUGAIN") }
        t.noiseGate = s.noiseGate.map { clamped(noiseGate: $0) }
        t.remoteOut = s.remoteOut.map { clamped(remoteOut: $0) }
        t.mixers = s.mixers.map { clamped(mixers: $0) }
        t.auxMode = s.auxMode.map { clamped(mode: $0, module: "AUXMODE") }
        t.inputMode = s.inputMode.map { clamped(mode: $0, module: "IN_MODE") }
        // px/py are where the Windows app draws its listening-position marker, not sound settings, and its table has no real range for them.
        t.delayMode = s.delayMode.map { DelayModeValue(mode: clamped(mode: $0.mode, module: "DELAYMODE"), px: $0.px, py: $0.py) }
        return (t, TuneChanges(from: s, to: t).details)
    }

    func clamped(mode v: UInt32, module: String) -> UInt32 { UInt32(param(module, "Mode")?.clamp(Double(v)) ?? Double(v)) }
}

/// Which settings differ between two tunes. Settings missing from either side are left out.
public struct TuneChanges: Equatable, Sendable {
    public var hpf: [String] = [], lpf: [String] = []
    /// Output → band positions.
    public var peq: [String: [Int]] = [:]
    public var delays: [String] = [], gains: [String] = [], outputModes: [String] = [], boosters: [String] = []
    public var master = false, noiseGate = false, remoteOut = false, routing = false, auxMode = false, inputMode = false, delayMode = false

    public init(from a: DeviceState, to b: DeviceState) {
        func near(_ x: Float, _ y: Float) -> Bool { abs(x - y) < 0.0005 }
        func diff<V>(_ x: [String: V], _ y: [String: V], _ same: (V, V) -> Bool) -> [String] {
            y.keys.filter { k in x[k].map { !same($0, y[k]!) } ?? false }.sorted { (channelNumber($0), $0) < (channelNumber($1), $1) }
        }
        func diff<V>(_ x: V?, _ y: V?, _ same: (V, V) -> Bool) -> Bool { if let x, let y { return !same(x, y) } else { return false } }
        let sameGain = { (x: GainValue, y: GainValue) in near(x.db, y.db) && x.mute == y.mute && x.phaseNormal == y.phaseNormal }
        hpf = diff(a.hpf, b.hpf, ==)
        lpf = diff(a.lpf, b.lpf, ==)
        for (ch, bands) in b.peq {
            guard let old = a.peq[ch], old.count == bands.count else { continue }
            let moved = bands.indices.filter { i in
                let x = old[i], y = bands[i]
                return !(x.fc == y.fc && near(x.gainDb, y.gainDb) && near(x.q, y.q) && x.type == y.type && x.bypass == y.bypass)
            }
            if !moved.isEmpty { peq[ch] = moved }
        }
        delays = diff(a.delays, b.delays) { near($0.ms, $1.ms) && $0.bypass == $1.bypass }
        gains = diff(a.gains, b.gains, sameGain)
        // `chn` is the output's own number as the DSP reports it, not a setting.
        outputModes = diff(a.outputModes, b.outputModes) { $0.site == $1.site && $0.side == $1.side && $0.speaker == $1.speaker }
        boosters = diff(a.boosters, b.boosters, near)
        master = diff(a.master, b.master, sameGain)
        noiseGate = diff(a.noiseGate, b.noiseGate) {
            near($0.thresholdDb, $1.thresholdDb) && near($0.ratio, $1.ratio) && $0.hold == $1.hold && $0.attack == $1.attack && $0.release == $1.release && $0.knee == $1.knee
        }
        remoteOut = diff(a.remoteOut, b.remoteOut, ==)
        routing = diff(a.mixers, b.mixers, ==)
        auxMode = diff(a.auxMode, b.auxMode, ==)
        inputMode = diff(a.inputMode, b.inputMode, ==)
        delayMode = diff(a.delayMode, b.delayMode, ==)
    }

    public var isEmpty: Bool { lines.isEmpty }

    public struct Line: Equatable, Identifiable, Sendable { public var title: String, detail: String; public var id: String { title } }

    /// One line per part of the tune that changes, for showing before an import.
    public var lines: [Line] {
        var out: [Line] = []
        func add(_ title: String, _ chs: [String]) { if !chs.isEmpty { out.append(Line(title: title, detail: chs.map(outputLabel).joined(separator: ", "))) } }
        add("High-pass", hpf)
        add("Low-pass", lpf)
        if !peq.isEmpty {
            out.append(Line(title: "EQ", detail: peq.keys.sorted { channelNumber($0) < channelNumber($1) }
                .map { "\(outputLabel($0)) (\(peq[$0]!.count))" }.joined(separator: ", ")))
        }
        add("Delay", delays)
        add("Level, mute, polarity", gains)
        add("Speaker type", outputModes)
        if master { out.append(Line(title: "Master", detail: "Volume, mute or polarity")) }
        add("Boost", boosters)
        var other: [String] = []
        if routing { other.append("input routing") }
        if noiseGate { other.append("noise gate") }
        if remoteOut { other.append("remote-out timing") }
        if auxMode { other.append("aux mode") }
        if inputMode { other.append("input mode") }
        if delayMode { other.append("listening position") }
        if !other.isEmpty { let s = other.joined(separator: ", "); out.append(Line(title: "Other", detail: s.prefix(1).uppercased() + s.dropFirst())) }
        return out
    }

    /// Every changed setting by name.
    var details: [String] {
        hpf.map { "\(outputLabel($0)) high-pass" } + lpf.map { "\(outputLabel($0)) low-pass" }
            + peq.keys.sorted { channelNumber($0) < channelNumber($1) }.flatMap { ch in peq[ch]!.map { "\(outputLabel(ch)) EQ band \($0 + 1)" } }
            + delays.map { "\(outputLabel($0)) delay" } + gains.map { "\(outputLabel($0)) level" } + outputModes.map { "\(outputLabel($0)) speaker type" }
            + boosters.map { "\($0) boost" }
            + [(master, "master"), (noiseGate, "noise gate"), (remoteOut, "remote out"), (routing, "routing"), (auxMode, "aux mode"), (inputMode, "input mode"), (delayMode, "listening position")]
            .filter(\.0).map(\.1)
    }
}
