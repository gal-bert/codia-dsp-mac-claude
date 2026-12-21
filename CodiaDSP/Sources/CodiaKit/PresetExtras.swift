import Foundation

/// Settings the DSP does not keep inside its presets: crossover, master volume and bass/mid/treble boost.
///
/// They live in the DSP's MCU and are global on the device. The Windows app never stores them per preset slot
/// either; it keeps one copy in its tune files (`McuPreset`) and, when such a file is loaded, writes them back
/// with the ordinary MCU set command (fun 19). This app does the same per slot: it saves a copy when a preset is
/// stored and writes it back after the preset is recalled, using the same set commands as the controls.
public struct McuPresetExtras: Codable, Equatable, Sendable {
    public var hpf: [String: CrossoverValue]
    public var lpf: [String: CrossoverValue]
    public var master: GainValue?
    public var boosters: [String: Float]
    public var savedAt: Date

    public init(from s: DeviceState, at date: Date = Date()) {
        hpf = s.hpf; lpf = s.lpf; master = s.master; boosters = s.boosters; savedAt = date
    }
}

/// One JSON file on this Mac: device (model + serial) → preset slot → extras.
public struct PresetExtrasStore: Sendable {
    public let url: URL

    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CodiaDSP/preset-extras.json")
    }

    public init(url: URL = PresetExtrasStore.defaultURL) { self.url = url }

    public static func deviceKey(_ info: DeviceInfo) -> String { "\(info.proId)-\(info.serial)" }

    public func extras(device: String, slot: Int) -> McuPresetExtras? { load()[device]?[String(slot)] }

    public func slots(device: String) -> Set<Int> { Set((load()[device] ?? [:]).keys.compactMap(Int.init)) }

    public func save(_ e: McuPresetExtras, device: String, slot: Int) throws {
        var all = load()
        all[device, default: [:]][String(slot)] = e
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(all).write(to: url, options: .atomic)
    }

    private func load() -> [String: [String: McuPresetExtras]] {
        guard let d = try? Data(contentsOf: url) else { return [:] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode([String: [String: McuPresetExtras]].self, from: d)) ?? [:]
    }
}
