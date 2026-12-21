import Foundation

// Protocol session: one request in flight, wait for a reply, retry once (UsbDataSend.Send).
// Write safety lives here, below the UI, so nothing can bypass it:
//   • forbidden commands (firmware/expansion, delete, bulk copy, raw ACK) are never sent;
//   • write commands are only sent when `writesEnabled` is true, otherwise they are logged as DRY RUN;
//   • writes are refused for models not in the database.

/// A HID connection that carries fixed-size reports without a report ID.
public protocol ReportTransport: AnyObject, Sendable {
    var reportSize: Int { get }
    var description: String { get }
    func send(report: [UInt8]) throws
    /// Called for every input report (report-ID byte already removed). Called on an arbitrary thread.
    func setInputHandler(_ handler: @escaping @Sendable ([UInt8]) -> Void)
    func setRemovalHandler(_ handler: @escaping @Sendable () -> Void)
    func close()
}

public struct TrafficEntry: Sendable, Identifiable {
    public enum Kind: String, Sendable { case sent = "→", received = "←", dryRun = "DRY", info = "·", error = "!" }
    public let id = UUID()
    public let time = Date()
    public let kind: Kind
    public let fun: UInt8?
    public let bytes: [UInt8]
    public let note: String
    public init(kind: Kind, fun: UInt8? = nil, bytes: [UInt8] = [], note: String = "") { self.kind = kind; self.fun = fun; self.bytes = bytes; self.note = note }
    public var line: String {
        let f = fun.map { " fun=\($0)" } ?? ""
        return "\(kind.rawValue)\(f) \(bytes.spacedHex) \(note)".trimmingCharacters(in: .whitespaces)
    }
}

public enum CodiaError: Error, LocalizedError, Equatable {
    case timeout(fun: UInt8)
    case forbiddenCommand(UInt8)
    case unknownModel(UInt8)
    case notDiscovered
    case unexpectedReply(expected: UInt8, got: UInt8)
    case badReply(String)
    case deviceError(UInt32)
    case transport(String)

    public var errorDescription: String? {
        switch self {
        case .timeout(let f): return "No reply from the DSP (command \(f))."
        case .forbiddenCommand(let f): return "Command \(f) is blocked by this app."
        case .unknownModel(let p): return "This DSP reports model id \(p), which is not in the Windows app's database. Writes are disabled."
        case .notDiscovered: return "The DSP has not answered the discovery request yet."
        case .unexpectedReply(let e, let g): return "Expected reply \(e), got \(g)."
        case .badReply(let s): return "Malformed reply: \(s)"
        case .deviceError(let e): return "The DSP reported error \(e)."
        case .transport(let s): return s
        }
    }
}

/// Lock-protected reply matcher. Reports are assembled synchronously on the transport's thread.
final class ReplyRouter: @unchecked Sendable {
    private let lock = NSLock()
    private var assembler = FrameAssembler()
    private var pending: CheckedContinuation<Frame, Error>?
    private var token = 0
    var log: (@Sendable (TrafficEntry) -> Void)?

    func arm(_ c: CheckedContinuation<Frame, Error>, timeout: Duration, fun: UInt8) {
        lock.lock()
        token += 1
        let my = token
        pending = c
        assembler.reset()
        lock.unlock()
        let ns = timeout.components.seconds * 1_000_000_000 + timeout.components.attoseconds / 1_000_000_000
        DispatchQueue.global().asyncAfter(deadline: .now() + .nanoseconds(Int(ns))) { [weak self] in
            self?.expire(token: my, fun: fun)
        }
    }

    private func expire(token t: Int, fun: UInt8) {
        lock.lock()
        guard t == token, let c = pending else { lock.unlock(); return }
        pending = nil
        lock.unlock()
        c.resume(throwing: CodiaError.timeout(fun: fun))
    }

    func fail(_ e: Error) {
        lock.lock(); let c = pending; pending = nil; lock.unlock()
        c?.resume(throwing: e)
    }

    func feed(_ report: [UInt8]) {
        lock.lock()
        let ev = assembler.feed(report)
        var resume: (CheckedContinuation<Frame, Error>, Frame)?
        if case .frame(let f) = ev, let c = pending { pending = nil; resume = (c, f) }
        lock.unlock()
        switch ev {
        case .frame(let f)?:
            log?(TrafficEntry(kind: .received, fun: f.fun, bytes: f.encoded(), note: resume == nil ? "(unsolicited)" : ""))
            resume.map { $0.0.resume(returning: $0.1) }
        case .error(let e, let raw)?:
            log?(TrafficEntry(kind: .error, bytes: raw, note: "framing: \(e)"))
        case nil: break
        }
    }
}

public actor CodiaDevice {
    public nonisolated let transport: ReportTransport
    private let router = ReplyRouter()
    private let logSink: @Sendable (TrafficEntry) -> Void

    public private(set) var header: (productID: UInt8, devAddr: UInt8) = (0xFF, 0xFF)
    public private(set) var info: DeviceInfo?
    public private(set) var model: ModelDefinition?
    /// When false (default), write commands are logged but not sent.
    public private(set) var writesEnabled = false

    public init(transport: ReportTransport, catalog: ModelCatalog = .shared, log: @escaping @Sendable (TrafficEntry) -> Void = { _ in }) {
        self.transport = transport
        self.catalog = catalog
        self.logSink = log
        router.log = log
        let r = router
        transport.setInputHandler { r.feed($0) }
    }
    private let catalog: ModelCatalog

    public func setWritesEnabled(_ on: Bool) throws {
        if on, let info, catalog.model(info.proId) == nil { throw CodiaError.unknownModel(info.proId) }
        if on, info == nil { throw CodiaError.notDiscovered }
        writesEnabled = on
        logSink(TrafficEntry(kind: .info, note: on ? "Writes ENABLED" : "Writes disabled (dry run)"))
    }

    // MARK: Core send

    /// Sends one frame and returns the reply. Returns nil if the command was a write and writes are off.
    @discardableResult
    public func send(_ fun: FunCode, payload: [UInt8], broadcast: Bool = false) async throws -> Frame? {
        if FunCode.forbidden.contains(fun) { throw CodiaError.forbiddenCommand(fun.rawValue) }
        let frame = Frame(productID: broadcast ? 0xFF : header.productID, devAddr: broadcast ? 0xFF : header.devAddr, fun: fun, payload: payload)
        let encoded = frame.encoded()
        if fun.isWrite {
            guard let info else { throw CodiaError.notDiscovered }
            guard catalog.model(info.proId) != nil else { throw CodiaError.unknownModel(info.proId) }
            if !writesEnabled {
                logSink(TrafficEntry(kind: .dryRun, fun: fun.rawValue, bytes: encoded, note: "not sent"))
                return nil
            }
        }
        var lastError: Error = CodiaError.timeout(fun: fun.rawValue)
        for attempt in 0 ... fun.retries {
            do {
                let reply = try await roundTrip(encoded, fun: fun, note: attempt > 0 ? "retry" : "")
                if fun.isWrite, reply.fun == FunCode.ack.rawValue, let ack = AckMessage.decode(reply.payload), ack.errType != 0 {
                    throw CodiaError.deviceError(ack.errType)
                }
                return reply
            } catch CodiaError.timeout(let f) {
                lastError = CodiaError.timeout(fun: f)
            }
        }
        throw lastError
    }

    private func roundTrip(_ encoded: [UInt8], fun: FunCode, note: String) async throws -> Frame {
        let reports = Frame.reports(for: encoded, reportSize: transport.reportSize)
        let t = transport, r = router, log = logSink
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<Frame, Error>) in
            r.arm(c, timeout: fun.timeout, fun: fun.rawValue)
            log(TrafficEntry(kind: .sent, fun: fun.rawValue, bytes: encoded, note: note))
            do { for rep in reports { try t.send(report: rep) } } catch { r.fail(CodiaError.transport("\(error)")) }
        }
    }

    private func expectReply(_ f: Frame?, _ fun: FunCode) throws -> Frame {
        guard let f else { throw CodiaError.badReply("no reply") }
        guard f.fun == fun.rawValue else { throw CodiaError.unexpectedReply(expected: fun.rawValue, got: f.fun) }
        return f
    }

    // MARK: Read commands

    public func discover() async throws -> DeviceInfo {
        let reply = try expectReply(try await send(.devInfoGet, payload: [], broadcast: true), .devInfoGet)
        let i = try DeviceInfo.decode(reply.payload, header: reply)
        header = (reply.productID, reply.devAddr)
        info = i
        model = catalog.model(i.proId)
        logSink(TrafficEntry(kind: .info, note: "Discovered ProId \(i.proId) (\(model?.name ?? "unknown model")), fw \(i.version), header \(String(format: "%02X %02X", reply.productID, reply.devAddr))"))
        return i
    }

    public func ping() async throws { _ = try await send(.onlineTest, payload: OnlineTestMessage().bytes) }

    public func readPresetInfo() async throws -> PresetInfo {
        try PresetInfo.decode(try expectReply(try await send(.presetInfoGet, payload: []), .presetInfoGet).payload)
    }

    public func readPresetName(slot: Int) async throws -> String {
        let f = try expectReply(try await send(.presetNameGet, payload: PresetNameMessage.request(slot: UInt32(slot)).bytes), .presetNameGet)
        return try PresetNameMessage.decode(f.payload).name
    }

    /// Reads one module. `template` supplies the module kind and index (and current values, as the Windows app sends).
    public func read(_ template: ModuleMessage) async throws -> ModuleMessage {
        let f = try expectReply(try await send(template.getFun, payload: template.bytes), template.getFun)
        let m = try template.parsingReply(f.payload)
        guard m.index == template.index else { throw CodiaError.badReply("index \(m.index) ≠ \(template.index)") }
        return m
    }

    public func readChannelPeq(_ template: ChannelPeqMessage) async throws -> ChannelPeqMessage {
        let f = try expectReply(try await send(.channelPeqGet, payload: template.bytes), .channelPeqGet)
        return try ChannelPeqMessage.decode(f.payload)
    }

    public func readDelays(count: Int, pindex: UInt8 = 0) async throws -> [DelayValue] {
        let f = try expectReply(try await send(.delaysGet, payload: DelaysMessage(pindex: pindex, count: UInt8(count), delays: nil).bytes), .delaysGet)
        return try DelaysMessage.decode(f.payload).delays ?? []
    }

    public func readMixers(index: UInt8, outputs: Int) async throws -> [UInt16] {
        let f = try expectReply(try await send(.mcuGet, payload: MixersMessage(index: index, masks: nil).bytes), .mcuGet)
        return try MixersMessage.decode(f.payload, outputs: outputs).masks ?? []
    }

    // MARK: Write commands (no-ops unless writes are enabled)

    @discardableResult public func write(_ m: ModuleMessage) async throws -> Bool { try await send(m.setFun, payload: m.bytes) != nil }
    @discardableResult public func writeChannelPeq(_ m: ChannelPeqMessage) async throws -> Bool { try await send(.channelPeqSet, payload: m.bytes) != nil }
    @discardableResult public func writeDelays(_ d: [DelayValue]) async throws -> Bool {
        try await send(.delaysSet, payload: DelaysMessage(count: UInt8(d.count), delays: d).bytes) != nil
    }
    @discardableResult public func writeMixers(index: UInt8, masks: [UInt16]) async throws -> Bool {
        try await send(.mcuSet, payload: MixersMessage(index: index, masks: masks).bytes) != nil
    }
    /// Stores the live tune into a user slot (2…7). Slot 1 is the factory default and is refused.
    @discardableResult public func storePreset(slot: Int, name: String) async throws -> Bool {
        guard (2 ... 7).contains(slot) else { throw CodiaError.badReply("slot \(slot) is not a user preset (2–7)") }
        return try await send(.presetSave, payload: PresetNameMessage(slot: UInt32(slot), name: name).bytes) != nil
    }
    @discardableResult public func recallPreset(slot: Int) async throws -> Bool {
        guard (1 ... 7).contains(slot) else { throw CodiaError.badReply("slot \(slot) out of range") }
        return try await send(.presetLoad, payload: U32Message(UInt32(slot)).bytes) != nil
    }
    @discardableResult public func setBootPreset(slot: Int) async throws -> Bool {
        guard (1 ... 7).contains(slot) else { throw CodiaError.badReply("slot \(slot) out of range") }
        return try await send(.bootPresetSet, payload: U32Message(UInt32(slot)).bytes) != nil
    }

    public func close() { transport.close() }
}

// MARK: - Full read (FrmMain.ReadForAck case 0 / AppCommon.GetDevParam + GetMcuParam)

public extension CodiaDevice {
    /// Reads the whole live tune. Only read commands are sent. `progress(done, total)` is called after each step.
    func readAll(progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async throws -> DeviceState {
        if info == nil { _ = try await discover() }
        guard let info else { throw CodiaError.notDiscovered }
        guard let m = model else { throw CodiaError.unknownModel(info.proId) }
        var s = DeviceState.defaults(for: m)
        s.info = info
        s.presets = try await readPresetInfo()

        var steps: [() async throws -> Void] = []
        for slot in (s.presets?.validSlots ?? []) where slot >= 1 && slot <= 31 {
            steps.append { s.presetNames[slot] = try await self.readPresetName(slot: slot) }
        }
        let outs = m.outputs
        if m.has("DELAY") {
            steps.append {
                let d = try await self.readDelays(count: m.addresses("DELAY").count)
                for (i, v) in d.enumerated() where i < outs.count { s.delays[outs[i]] = v }
            }
        }
        for ch in outs {
            guard let a = m.address("GAIN", channel: ch) else { continue }
            steps.append {
                if case .gain(_, _, let v) = try await self.read(.gain(index: a.mdindex, pindex: 0, s.gains[ch] ?? GainValue())) { s.gains[ch] = v }
            }
        }
        for ch in outs where !(s.peq[ch] ?? []).isEmpty {
            steps.append {
                let r = try await self.readChannelPeq(ChannelPeqMessage(channel: UInt8(channelNumber(ch)), bands: s.peq[ch] ?? []))
                s.peq["Out\(r.channel)"] = r.bands
            }
        }
        if let a = m.addresses("DELAYMODE").first, let dm = s.delayMode {
            steps.append { if case .delayMode(_, _, let v) = try await self.read(.delayMode(index: a.mdindex, pindex: 0, dm)) { s.delayMode = v } }
        }
        // MCU modules (fun 18)
        if let a = m.addresses("MCUGAIN").first {
            steps.append { if case .masterGain(_, let v) = try await self.read(.masterGain(index: a.mdindex, s.master ?? GainValue())) { s.master = v } }
        }
        for a in m.addresses("BOOSTER") {
            steps.append { if case .booster(_, let v) = try await self.read(.booster(index: a.mdindex, db: s.boosters[a.channel] ?? 0)) { s.boosters[a.channel] = v } }
        }
        for (module, isHigh) in [("HPF", true), ("LPF", false)] {
            for a in m.addresses(module) {
                let cur = (isHigh ? s.hpf : s.lpf)[a.channel] ?? CrossoverValue(fc: isHigh ? 20 : 22000, type: 1, bypass: true)
                steps.append {
                    if case .crossover(_, let v) = try await self.read(.crossover(index: a.mdindex, cur)) {
                        if isHigh { s.hpf[a.channel] = v } else { s.lpf[a.channel] = v }
                    }
                }
            }
        }
        if let a = m.addresses("NG").first, let ng = s.noiseGate {
            steps.append { if case .noiseGate(_, let v) = try await self.read(.noiseGate(index: a.mdindex, ng)) { s.noiseGate = v } }
        }
        if let a = m.addresses("REMOUT").first, let ro = s.remoteOut {
            steps.append { if case .remoteOut(_, let v) = try await self.read(.remoteOut(index: a.mdindex, ro)) { s.remoteOut = v } }
        }
        for a in m.addresses("OUTMODE") {
            let cur = s.outputModes[a.channel] ?? OutputModeValue(chn: UInt8(channelNumber(a.channel)), site: 0, side: 0, speaker: 7)
            steps.append { if case .outputMode(_, let v) = try await self.read(.outputMode(index: a.mdindex, cur)) { s.outputModes[a.channel] = v } }
        }
        if let a = m.addresses("AUXMODE").first {
            steps.append { if case .auxMode(_, let v) = try await self.read(.auxMode(index: a.mdindex, mode: s.auxMode ?? 0)) { s.auxMode = v } }
        }
        if let a = m.addresses("IN_MODE").first {
            steps.append { if case .inputMode(_, let v) = try await self.read(.inputMode(index: a.mdindex, mode: s.inputMode ?? 0)) { s.inputMode = v } }
        }
        if let a = m.addresses("MIXERS").first {
            steps.append { s.mixers = try await self.readMixers(index: UInt8(a.mdindex), outputs: m.outputCount) }
        }

        progress(0, steps.count)
        for (i, step) in steps.enumerated() {
            try await step()
            progress(i + 1, steps.count)
        }
        return s
    }
}
