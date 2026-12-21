import Foundation

// Payload structs, byte-for-byte as the Windows app marshals them (PROTOCOL.md §4).
// Each type knows its own layout; `Pindex` selects a preset slot for reads (0 = live state).

public protocol WirePayload: Sendable {
    func encode(into w: inout ByteWriter)
}
public extension WirePayload {
    var bytes: [UInt8] { var w = ByteWriter(); encode(into: &w); return w.data }
}

// MARK: - Value types (shared between messages and DeviceState)

public struct GainValue: Codable, Equatable, Sendable {
    public var db: Float
    public var mute: Bool
    /// true = normal polarity (wire 1), false = inverted (wire 0).
    public var phaseNormal: Bool
    public init(db: Float = 0, mute: Bool = false, phaseNormal: Bool = true) { self.db = db; self.mute = mute; self.phaseNormal = phaseNormal }
    func encode(into w: inout ByteWriter) { w.f32(db); w.u8(mute ? 1 : 0); w.u8(phaseNormal ? 1 : 0); w.zeros(2) }
    static func read(_ r: inout ByteReader) throws -> GainValue {
        let v = try r.f32(); let m = try r.u8(); let p = try r.u8(); try r.skip(2)
        return GainValue(db: v, mute: m != 0, phaseNormal: p != 0)
    }
}

public struct DelayValue: Codable, Equatable, Sendable {
    public var ms: Float
    public var bypass: Bool
    public init(ms: Float = 0, bypass: Bool = false) { self.ms = ms; self.bypass = bypass }
    func encode(into w: inout ByteWriter) { w.f32(ms); w.u8(bypass ? 1 : 0); w.zeros(3) }
    static func read(_ r: inout ByteReader) throws -> DelayValue {
        let t = try r.f32(); let b = try r.u8(); try r.skip(3); return DelayValue(ms: t, bypass: b != 0)
    }
}

public struct PeqBand: Codable, Equatable, Sendable {
    public var fc: UInt32
    public var gainDb: Float
    public var q: Float
    /// 0 = peaking. The Windows UI never sends anything else.
    public var type: UInt8
    public var bypass: Bool
    public init(fc: UInt32, gainDb: Float = 0, q: Float = 4.32, type: UInt8 = 0, bypass: Bool = false) {
        self.fc = fc; self.gainDb = gainDb; self.q = q; self.type = type; self.bypass = bypass
    }
    func encode(into w: inout ByteWriter) { w.u32(fc); w.f32(gainDb); w.f32(q); w.u8(type); w.u8(bypass ? 1 : 0); w.zeros(2) }
    static func read(_ r: inout ByteReader) throws -> PeqBand {
        let fc = try r.u32(); let g = try r.f32(); let q = try r.f32(); let t = try r.u8(); let b = try r.u8(); try r.skip(2)
        return PeqBand(fc: fc, gainDb: g, q: q, type: t, bypass: b != 0)
    }
}

public struct CrossoverValue: Codable, Equatable, Sendable {
    public var fc: UInt32
    /// Index into the model's filter-type list (Param HPF/LPF Type fixedval).
    public var type: UInt8
    public var bypass: Bool
    public init(fc: UInt32, type: UInt8, bypass: Bool) { self.fc = fc; self.type = type; self.bypass = bypass }
    func encode(into w: inout ByteWriter) { w.u32(fc); w.u8(type); w.u8(bypass ? 1 : 0); w.zeros(2) }
    static func read(_ r: inout ByteReader) throws -> CrossoverValue {
        let fc = try r.u32(); let t = try r.u8(); let b = try r.u8(); try r.skip(2); return CrossoverValue(fc: fc, type: t, bypass: b != 0)
    }
}

public struct DynamicsValue: Codable, Equatable, Sendable {  // RmsDrc layout, used by the noise gate
    public var thresholdDb: Float
    public var ratio: Float
    public var hold: UInt32
    public var attack: UInt32
    public var release: UInt32
    public var knee: UInt32
    public init(thresholdDb: Float, ratio: Float, hold: UInt32, attack: UInt32, release: UInt32, knee: UInt32) {
        self.thresholdDb = thresholdDb; self.ratio = ratio; self.hold = hold; self.attack = attack; self.release = release; self.knee = knee
    }
    func encode(into w: inout ByteWriter) { w.f32(thresholdDb); w.f32(ratio); w.u32(hold); w.u32(attack); w.u32(release); w.u32(knee) }
    static func read(_ r: inout ByteReader) throws -> DynamicsValue {
        DynamicsValue(thresholdDb: try r.f32(), ratio: try r.f32(), hold: try r.u32(), attack: try r.u32(), release: try r.u32(), knee: try r.u32())
    }
}

public struct OutputModeValue: Codable, Equatable, Sendable {
    public var chn: UInt8, site: UInt8, side: UInt8, speaker: UInt8
    public init(chn: UInt8, site: UInt8, side: UInt8, speaker: UInt8) { self.chn = chn; self.site = site; self.side = side; self.speaker = speaker }
}

public struct RemoteOutValue: Codable, Equatable, Sendable {
    public var onMs: UInt16, offMs: UInt16
    public init(onMs: UInt16, offMs: UInt16) { self.onMs = onMs; self.offMs = offMs }
}

public struct DelayModeValue: Codable, Equatable, Sendable {
    public var mode: UInt32, px: Int16, py: Int16
    public init(mode: UInt32, px: Int16, py: Int16) { self.mode = mode; self.px = px; self.py = py }
}

// MARK: - Module messages (single-struct payloads addressed by mdindex)

/// DevModule header: u16 index, u8 pindex, u8 0.
func writeDevModule(_ w: inout ByteWriter, index: UInt16, pindex: UInt8) { w.u16(index); w.u8(pindex); w.u8(0) }
/// McuModule header: u16 index, u8 0, u8 0.
func writeMcuModule(_ w: inout ByteWriter, index: UInt16) { w.u16(index); w.zeros(2) }

public enum ModuleMessage: Sendable, Equatable {
    // DSP modules (fun 5/6)
    case gain(index: UInt16, pindex: UInt8, GainValue)
    case delay(index: UInt16, pindex: UInt8, DelayValue)
    case peq(index: UInt16, pindex: UInt8, PeqBand)
    case delayMode(index: UInt16, pindex: UInt8, DelayModeValue)
    // MCU modules (fun 18/19)
    case crossover(index: UInt16, CrossoverValue)
    case masterGain(index: UInt16, GainValue)
    case noiseGate(index: UInt16, DynamicsValue)
    case booster(index: UInt16, db: Float)
    case remoteOut(index: UInt16, RemoteOutValue)
    case outputMode(index: UInt16, OutputModeValue)
    case auxMode(index: UInt16, mode: UInt32)
    case inputMode(index: UInt16, mode: UInt32)

    public var isMcu: Bool {
        switch self {
        case .gain, .delay, .peq, .delayMode: return false
        default: return true
        }
    }
    public var getFun: FunCode { isMcu ? .mcuGet : .dspGet }
    public var setFun: FunCode { isMcu ? .mcuSet : .dspSet }

    public var index: UInt16 {
        switch self {
        case .gain(let i, _, _), .delay(let i, _, _), .peq(let i, _, _), .delayMode(let i, _, _): return i
        case .crossover(let i, _), .masterGain(let i, _), .noiseGate(let i, _), .booster(let i, _),
             .remoteOut(let i, _), .outputMode(let i, _), .auxMode(let i, _), .inputMode(let i, _): return i
        }
    }

    public var bytes: [UInt8] {
        var w = ByteWriter()
        switch self {
        case let .gain(i, p, v): writeDevModule(&w, index: i, pindex: p); v.encode(into: &w)
        case let .delay(i, p, v): writeDevModule(&w, index: i, pindex: p); v.encode(into: &w)
        case let .peq(i, p, v): writeDevModule(&w, index: i, pindex: p); v.encode(into: &w)
        case let .delayMode(i, p, v): writeDevModule(&w, index: i, pindex: p); w.u32(v.mode); w.i16(v.px); w.i16(v.py)
        case let .crossover(i, v): writeMcuModule(&w, index: i); v.encode(into: &w)
        case let .masterGain(i, v): writeMcuModule(&w, index: i); v.encode(into: &w)
        case let .noiseGate(i, v): writeMcuModule(&w, index: i); v.encode(into: &w)
        case let .booster(i, db): writeDevModule(&w, index: i, pindex: 0); w.f32(db)   // ProBooster derives from DevModule
        case let .remoteOut(i, v): writeMcuModule(&w, index: i); w.u16(v.onMs); w.u16(v.offMs)
        case let .outputMode(i, v): writeMcuModule(&w, index: i); w.u8(v.chn); w.u8(v.site); w.u8(v.side); w.u8(v.speaker)
        case let .auxMode(i, m): writeMcuModule(&w, index: i); w.u32(m)
        case let .inputMode(i, m): writeMcuModule(&w, index: i); w.u32(m)
        }
        return w.data
    }

    /// Parses a reply payload shaped like `self` (same case), keeping the index from the reply.
    public func parsingReply(_ payload: [UInt8]) throws -> ModuleMessage {
        var r = ByteReader(payload)
        let index = try r.u16(); let pindex = try r.u8(); try r.skip(1)
        switch self {
        case .gain: return .gain(index: index, pindex: pindex, try GainValue.read(&r))
        case .delay: return .delay(index: index, pindex: pindex, try DelayValue.read(&r))
        case .peq: return .peq(index: index, pindex: pindex, try PeqBand.read(&r))
        case .delayMode: return .delayMode(index: index, pindex: pindex, DelayModeValue(mode: try r.u32(), px: try r.i16(), py: try r.i16()))
        case .crossover: return .crossover(index: index, try CrossoverValue.read(&r))
        case .masterGain: return .masterGain(index: index, try GainValue.read(&r))
        case .noiseGate: return .noiseGate(index: index, try DynamicsValue.read(&r))
        case .booster: return .booster(index: index, db: try r.f32())
        case .remoteOut: return .remoteOut(index: index, RemoteOutValue(onMs: try r.u16(), offMs: try r.u16()))
        case .outputMode: return .outputMode(index: index, OutputModeValue(chn: try r.u8(), site: try r.u8(), side: try r.u8(), speaker: try r.u8()))
        case .auxMode: return .auxMode(index: index, mode: try r.u32())
        case .inputMode: return .inputMode(index: index, mode: try r.u32())
        }
    }
}

// MARK: - Array messages

public struct ChannelPeqMessage: WirePayload, Equatable {
    public var pindex: UInt8, channel: UInt8, bands: [PeqBand]
    public init(pindex: UInt8 = 0, channel: UInt8, bands: [PeqBand]) { self.pindex = pindex; self.channel = channel; self.bands = bands }
    public func encode(into w: inout ByteWriter) {
        w.u8(pindex); w.u8(channel); w.u8(UInt8(bands.count)); w.u8(0)
        for b in bands { b.encode(into: &w) }
    }
    public static func decode(_ payload: [UInt8]) throws -> ChannelPeqMessage {
        var r = ByteReader(payload)
        let p = try r.u8(); let ch = try r.u8(); let n = try r.u8(); try r.skip(1)
        var bands: [PeqBand] = []
        for _ in 0 ..< n { bands.append(try PeqBand.read(&r)) }
        return ChannelPeqMessage(pindex: p, channel: ch, bands: bands)
    }
}

public struct DelaysMessage: WirePayload, Equatable {
    public var pindex: UInt8, count: UInt8, delays: [DelayValue]?
    /// `delays == nil` builds the read request (header only).
    public init(pindex: UInt8 = 0, count: UInt8, delays: [DelayValue]?) { self.pindex = pindex; self.count = count; self.delays = delays }
    public func encode(into w: inout ByteWriter) {
        w.u8(pindex); w.u8(count); w.zeros(2)
        for d in delays ?? [] { d.encode(into: &w) }
    }
    public static func decode(_ payload: [UInt8]) throws -> DelaysMessage {
        var r = ByteReader(payload)
        let p = try r.u8(); let n = try r.u8(); try r.skip(2)
        var ds: [DelayValue] = []
        for _ in 0 ..< n { ds.append(try DelayValue.read(&r)) }
        return DelaysMessage(pindex: p, count: n, delays: ds)
    }
}

public struct MixersMessage: WirePayload, Equatable {
    public var index: UInt8
    /// mask[o] bit i ⇒ input i feeds output o. nil = read request.
    public var masks: [UInt16]?
    public init(index: UInt8, masks: [UInt16]?) { self.index = index; self.masks = masks }
    public func encode(into w: inout ByteWriter) {
        w.u8(index); w.zeros(3)
        for m in masks ?? [] { w.u16(m) }
        if (masks?.count ?? 0) % 2 == 1 { w.zeros(2) }   // keep word alignment (never needed for 4/6/8 outputs)
    }
    public static func decode(_ payload: [UInt8], outputs: Int) throws -> MixersMessage {
        var r = ByteReader(payload)
        let i = try r.u8(); try r.skip(3)
        var ms: [UInt16] = []
        for _ in 0 ..< outputs where r.remaining >= 2 { ms.append(try r.u16()) }
        return MixersMessage(index: i, masks: ms)
    }
}

// MARK: - System messages

public struct DeviceInfo: Codable, Equatable, Sendable {
    public var proId: UInt8, devAddr: UInt8
    public var version: String, date: String, serial: String
    /// Header bytes from the discovery reply, used for all later frames.
    public var headerProductID: UInt8, headerDevAddr: UInt8

    public static func decode(_ payload: [UInt8], header: Frame) throws -> DeviceInfo {
        var r = ByteReader(payload)
        let pid = try r.u8(); let addr = try r.u8(); try r.skip(2)
        let v1 = try r.u8(), v2 = try r.u8(), v3 = try r.u16()
        let y = try r.u16(), m = try r.u8(), d = try r.u8()
        let s1 = try r.u32(), s2 = try r.u32()
        return DeviceInfo(proId: pid, devAddr: addr, version: "\(v1).\(v2).\(v3)",
                          date: String(format: "%04d-%02d-%02d", y, m, d),
                          serial: String(format: "%08X%08X", s1, s2),
                          headerProductID: header.productID, headerDevAddr: header.devAddr)
    }
}

public struct PresetInfo: Codable, Equatable, Sendable {
    public var bootPreset: UInt32, validMask: UInt32, currentPreset: UInt32
    public var validSlots: [Int] { (0 ..< 32).filter { validMask & (1 << UInt32($0)) != 0 } }
    public static func decode(_ payload: [UInt8]) throws -> PresetInfo {
        var r = ByteReader(payload)
        return PresetInfo(bootPreset: try r.u32(), validMask: try r.u32(), currentPreset: try r.u32())
    }
}

public struct PresetNameMessage: WirePayload, Equatable {
    public var slot: UInt32, name: String
    public init(slot: UInt32, name: String) { self.slot = slot; self.name = name }
    /// Name request: 20 NUL bytes, as the Windows app sends.
    public static func request(slot: UInt32) -> PresetNameMessage { PresetNameMessage(slot: slot, name: "") }
    public func encode(into w: inout ByteWriter) {
        w.u32(slot)
        if name.isEmpty { w.zeros(20); return }
        let ascii = name.unicodeScalars.map { $0.isASCII && $0.value >= 0x20 ? UInt8($0.value) : UInt8(ascii: "?") }
        let padded = Array(ascii.prefix(20)) + [UInt8](repeating: 0x20, count: max(0, 20 - ascii.count))
        w.bytes(padded)
    }
    public static func decode(_ payload: [UInt8]) throws -> PresetNameMessage {
        var r = ByteReader(payload)
        let slot = try r.u32(); let raw = try r.bytes(20)
        let s = String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        return PresetNameMessage(slot: slot, name: s)
    }
}

public struct U32Message: WirePayload, Equatable {  // ProPresetLoad (fun 8, 11)
    public var value: UInt32
    public init(_ v: UInt32) { value = v }
    public func encode(into w: inout ByteWriter) { w.u32(value) }
}

public struct OnlineTestMessage: WirePayload { public init() {}; public func encode(into w: inout ByteWriter) { w.zeros(8) } }
public struct EmptyMessage: WirePayload { public init() {}; public func encode(into w: inout ByteWriter) {} }

public struct AckMessage: Equatable, Sendable {
    public var errType: UInt32
    public static func decode(_ payload: [UInt8]) -> AckMessage? {
        guard payload.count >= 12 else { return nil }
        var r = ByteReader(payload, offset: 8)
        return (try? r.u32()).map { AckMessage(errType: $0) }
    }
}
