import Foundation

/// An in-memory stand-in for the DSP, for offline development and tests.
/// It answers the way PROTOCOL.md says the device should: reads are echoed back filled in, writes get an ACK (fun 1).
/// This is an assumption about the hardware, not a recording of it.
public final class SimulatedTransport: ReportTransport, @unchecked Sendable {
    public let reportSize: Int
    public let model: ModelDefinition
    public var description: String { "Simulated \(model.name) (ProId \(model.proId))" }

    private let lock = NSLock()
    private var assembler = FrameAssembler()
    private var input: (@Sendable ([UInt8]) -> Void)?
    private var removal: (@Sendable () -> Void)?
    public private(set) var state: DeviceState
    public private(set) var writesReceived: [Frame] = []
    public private(set) var framesReceived: [Frame] = []
    /// Drop the next N requests without replying (to test timeouts/retries).
    public var dropNext = 0
    public var replyDelay: TimeInterval = 0.002

    /// What a DSP preset holds: the DSP-side modules (output gain, delay, PEQ, delay mode). MCU settings
    /// (crossover, master, boosts, routing, …) are global on the device and are not part of a preset.
    struct DspPreset { var gains: [String: GainValue]; var delays: [String: DelayValue]; var peq: [String: [PeqBand]]; var delayMode: DelayModeValue? }
    private var slots: [UInt32: DspPreset] = [:]
    private static func dspPart(_ s: DeviceState) -> DspPreset { DspPreset(gains: s.gains, delays: s.delays, peq: s.peq, delayMode: s.delayMode) }

    /// - Parameter demoTune: start from `DeviceState.demo(for:)` (a plausible tune for UI demos) instead of factory defaults.
    public init(model: ModelDefinition, reportSize: Int = 64, demoTune: Bool = false) {
        self.model = model
        self.reportSize = reportSize
        var s = demoTune ? DeviceState.demo(for: model) : DeviceState.defaults(for: model)
        s.presets = PresetInfo(bootPreset: 1, validMask: 0b110, currentPreset: 1)
        s.presetNames[2] = "Sim tune"
        self.state = s
        slots[1] = Self.dspPart(DeviceState.defaults(for: model))
        slots[2] = Self.dspPart(s)
    }

    public func setInputHandler(_ handler: @escaping @Sendable ([UInt8]) -> Void) { lock.lock(); input = handler; lock.unlock() }
    public func setRemovalHandler(_ handler: @escaping @Sendable () -> Void) { lock.lock(); removal = handler; lock.unlock() }
    public func close() {}

    public func send(report: [UInt8]) throws {
        precondition(report.count == reportSize, "reports must be exactly reportSize bytes")
        lock.lock()
        let ev = assembler.feed(report)
        var reply: Frame?
        if case .frame(let f)? = ev {
            framesReceived.append(f)
            if dropNext > 0 { dropNext -= 1 } else { reply = handle(f) }
        }
        let sink = input
        lock.unlock()
        guard let reply, let sink else { return }
        let reports = Frame.reports(for: reply.encoded(), reportSize: reportSize)
        DispatchQueue.global().asyncAfter(deadline: .now() + replyDelay) { for r in reports { sink(r) } }
    }

    private var pid: UInt8 { model.proId }

    private func ack() -> Frame {
        var w = ByteWriter(); w.zeros(8); w.u32(0)
        return Frame(productID: pid, devAddr: 0, fun: .ack, payload: w.data)
    }

    // Called with lock held.
    private func handle(_ f: Frame) -> Frame? {
        guard let fun = f.funCode else { return nil }
        if fun.isWrite { writesReceived.append(f) }
        func reply(_ p: [UInt8]) -> Frame { Frame(productID: pid, devAddr: 0, fun: fun, payload: p) }
        switch fun {
        case .devInfoGet:
            var w = ByteWriter()
            w.u8(pid); w.u8(0); w.zeros(2); w.u8(1); w.u8(0); w.u16(52); w.u16(2019); w.u8(10); w.u8(29); w.u32(0x12345678); w.u32(0x9ABCDEF0)
            return reply(w.data)
        case .onlineTest: return reply(f.payload)
        case .presetInfoGet:
            let p = state.presets ?? PresetInfo(bootPreset: 1, validMask: 2, currentPreset: 1)
            var w = ByteWriter(); w.u32(p.bootPreset); w.u32(p.validMask); w.u32(p.currentPreset)
            return reply(w.data)
        case .presetNameGet:
            guard let req = try? PresetNameMessage.decode(f.payload) else { return nil }
            return reply(PresetNameMessage(slot: req.slot, name: state.presetNames[Int(req.slot)] ?? "").bytes)
        case .presetSave:
            if let m = try? PresetNameMessage.decode(f.payload) {
                state.presetNames[Int(m.slot)] = m.name
                state.presets?.validMask |= 1 << m.slot
                slots[UInt32(m.slot)] = Self.dspPart(state)
            }
            return ack()
        case .presetLoad, .bootPresetSet:
            var r = ByteReader(f.payload)
            if let n = try? r.u32() {
                if fun == .presetLoad {
                    state.presets?.currentPreset = n
                    if let p = slots[n] { state.gains = p.gains; state.delays = p.delays; state.peq = p.peq; state.delayMode = p.delayMode }
                } else { state.presets?.bootPreset = n }
            }
            return ack()
        case .delaysGet:
            let ds = model.outputs.map { state.delays[$0] ?? DelayValue() }
            return reply(DelaysMessage(count: UInt8(ds.count), delays: ds).bytes)
        case .delaysSet:
            if let m = try? DelaysMessage.decode(f.payload) { for (i, d) in (m.delays ?? []).enumerated() where i < model.outputs.count { state.delays[model.outputs[i]] = d } }
            return ack()
        case .channelPeqGet:
            guard let m = try? ChannelPeqMessage.decode(f.payload) else { return nil }
            return reply(ChannelPeqMessage(channel: m.channel, bands: state.peq["Out\(m.channel)"] ?? []).bytes)
        case .channelPeqSet:
            if let m = try? ChannelPeqMessage.decode(f.payload) { state.peq["Out\(m.channel)"] = m.bands }
            return ack()
        case .dspGet, .mcuGet:
            return moduleReply(f, fun: fun, set: false).map(reply)
        case .dspSet, .mcuSet:
            _ = moduleReply(f, fun: fun, set: true)
            return ack()
        default:
            return nil
        }
    }

    /// Looks up mdindex for this function group, applies a set or produces the get reply.
    private func moduleReply(_ f: Frame, fun: FunCode, set: Bool) -> [UInt8]? {
        guard f.payload.count >= 4 else { return nil }
        let idx = UInt16(f.payload[0]) | UInt16(f.payload[1]) << 8
        let group: UInt8 = (fun == .dspGet || fun == .dspSet) ? 5 : 18
        guard let a = model.modules.first(where: { $0.mdindex == idx && $0.funget == group }) else { return nil }
        let ch = a.channel
        func parsed(_ t: ModuleMessage) -> ModuleMessage? { try? t.parsingReply(f.payload) }
        switch a.module {
        case "GAIN":
            if set, case .gain(_, _, let v)? = parsed(.gain(index: idx, pindex: 0, GainValue())) { state.gains[ch] = v }
            return ModuleMessage.gain(index: idx, pindex: 0, state.gains[ch] ?? GainValue()).bytes
        case "DELAY":
            if set, case .delay(_, _, let v)? = parsed(.delay(index: idx, pindex: 0, DelayValue())) { state.delays[ch] = v }
            return ModuleMessage.delay(index: idx, pindex: 0, state.delays[ch] ?? DelayValue()).bytes
        case "PEQ":
            if set, case .peq(_, _, let v)? = parsed(.peq(index: idx, pindex: 0, PeqBand(fc: 0))), state.peq[ch]?.indices.contains(a.band) == true { state.peq[ch]![a.band] = v }
            return ModuleMessage.peq(index: idx, pindex: 0, state.peq[ch]?[safe: a.band] ?? PeqBand(fc: 1000)).bytes
        case "DELAYMODE":
            let cur = state.delayMode ?? DelayModeValue(mode: 0, px: 0, py: 0)
            if set, case .delayMode(_, _, let v)? = parsed(.delayMode(index: idx, pindex: 0, cur)) { state.delayMode = v }
            return ModuleMessage.delayMode(index: idx, pindex: 0, state.delayMode ?? cur).bytes
        case "HPF", "LPF":
            let hi = a.module == "HPF"
            let cur = (hi ? state.hpf : state.lpf)[ch] ?? CrossoverValue(fc: 1000, type: 1, bypass: true)
            if set, case .crossover(_, let v)? = parsed(.crossover(index: idx, cur)) { if hi { state.hpf[ch] = v } else { state.lpf[ch] = v } }
            return ModuleMessage.crossover(index: idx, (hi ? state.hpf : state.lpf)[ch] ?? cur).bytes
        case "MCUGAIN":
            if set, case .masterGain(_, let v)? = parsed(.masterGain(index: idx, GainValue())) { state.master = v }
            return ModuleMessage.masterGain(index: idx, state.master ?? GainValue()).bytes
        case "BOOSTER":
            if set, case .booster(_, let v)? = parsed(.booster(index: idx, db: 0)) { state.boosters[ch] = v }
            return ModuleMessage.booster(index: idx, db: state.boosters[ch] ?? 0).bytes
        case "NG":
            let cur = state.noiseGate ?? DynamicsValue(thresholdDb: -120, ratio: 100, hold: 0, attack: 45, release: 724, knee: 0)
            if set, case .noiseGate(_, let v)? = parsed(.noiseGate(index: idx, cur)) { state.noiseGate = v }
            return ModuleMessage.noiseGate(index: idx, state.noiseGate ?? cur).bytes
        case "REMOUT":
            let cur = state.remoteOut ?? RemoteOutValue(onMs: 0, offMs: 0)
            if set, case .remoteOut(_, let v)? = parsed(.remoteOut(index: idx, cur)) { state.remoteOut = v }
            return ModuleMessage.remoteOut(index: idx, state.remoteOut ?? cur).bytes
        case "OUTMODE":
            let cur = state.outputModes[ch] ?? OutputModeValue(chn: 0, site: 0, side: 0, speaker: 7)
            if set, case .outputMode(_, let v)? = parsed(.outputMode(index: idx, cur)) { state.outputModes[ch] = v }
            return ModuleMessage.outputMode(index: idx, state.outputModes[ch] ?? cur).bytes
        case "AUXMODE":
            if set, case .auxMode(_, let v)? = parsed(.auxMode(index: idx, mode: 0)) { state.auxMode = v }
            return ModuleMessage.auxMode(index: idx, mode: state.auxMode ?? 0).bytes
        case "IN_MODE":
            if set, case .inputMode(_, let v)? = parsed(.inputMode(index: idx, mode: 0)) { state.inputMode = v }
            return ModuleMessage.inputMode(index: idx, mode: state.inputMode ?? 0).bytes
        case "MIXERS":
            if set, let m = try? MixersMessage.decode(f.payload, outputs: model.outputCount) { state.mixers = m.masks }
            return MixersMessage(index: UInt8(idx), masks: state.mixers ?? []).bytes
        default:
            return nil
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
