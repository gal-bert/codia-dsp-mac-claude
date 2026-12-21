import CodiaKit
import Foundation
import Observation

/// UI-facing state and actions. Edits update `state` immediately and queue one coalesced write per parameter.
/// While writes are disabled the queued frames are logged as DRY RUN by CodiaDevice and never sent.
@MainActor @Observable
final class DeviceController {
    enum Connection: Equatable { case disconnected, connecting, connected(simulated: Bool) }

    var connection: Connection = .disconnected
    var model: ModelDefinition?
    var state = DeviceState()
    var hasFullRead = false
    var isBusy = false
    var progress: (done: Int, total: Int) = (0, 0)
    var writesEnabled = false
    var lastSnapshotURL: URL?
    var errorMessage: String?
    var log: [TrafficEntry] = []
    var transportDescription = ""
    /// UI selection shared by the console panels (EQ, crossover and the car view follow it).
    var selectedChannel = "Out0"
    var selectedBand = 0
    /// Preset slots for which this Mac holds crossover / master / boost settings (see `McuPresetExtras`).
    var presetExtrasSlots: Set<Int> = []
    private let extrasStore = PresetExtrasStore()
    private var deviceKey: String? { state.info.map(PresetExtrasStore.deviceKey) }

    private var device: CodiaDevice?
    private var pending: [String: @Sendable (CodiaDevice) async throws -> Void] = [:]
    private var pendingOrder: [String] = []
    private var sender: Task<Void, Never>?
    private var keepAlive: Task<Void, Never>?

    var isConnected: Bool { if case .connected = connection { return true }; return false }
    var isSimulated: Bool { connection == .connected(simulated: true) }

    // MARK: Connection

    func connectUSB() { connect { try HIDTransport.open() } }

    func connectSimulator(proId: UInt8) {
        guard let m = ModelCatalog.shared.model(proId) else { return }
        connect { SimulatedTransport(model: m, demoTune: true) }
    }

    private func connect(_ make: @escaping () throws -> ReportTransport) {
        disconnect()
        connection = .connecting
        errorMessage = nil
        do {
            let t = try make()
            transportDescription = t.description
            let dev = CodiaDevice(transport: t, log: { [weak self] e in Task { @MainActor in self?.append(e) } })
            t.setRemovalHandler { [weak self] in Task { @MainActor in self?.deviceRemoved() } }
            device = dev
            connection = .connected(simulated: t is SimulatedTransport)
            Task { await readAll() }
        } catch {
            connection = .disconnected
            errorMessage = error.localizedDescription
        }
    }

    func disconnect() {
        keepAlive?.cancel(); keepAlive = nil
        sender?.cancel(); sender = nil
        pending.removeAll(); pendingOrder.removeAll()
        if let d = device { Task { await d.close() } }
        device = nil
        connection = .disconnected
        writesEnabled = false
        hasFullRead = false
        model = nil
        state = DeviceState()
    }

    private func deviceRemoved() {
        append(TrafficEntry(kind: .error, note: "USB device removed"))
        disconnect()
        errorMessage = "The DSP was disconnected."
    }

    private func append(_ e: TrafficEntry) {
        log.append(e)
        if log.count > 2000 { log.removeFirst(log.count - 2000) }
    }

    func clearLog() { log.removeAll() }

    // MARK: Reading

    func readAll() async {
        guard let device, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let info = try await device.discover()
            model = ModelCatalog.shared.model(info.proId)
            guard model != nil else {
                errorMessage = CodiaError.unknownModel(info.proId).localizedDescription
                state.info = info
                return
            }
            let s = try await device.readAll { done, total in Task { @MainActor in self.progress = (done, total) } }
            state = s
            hasFullRead = true
            if let m = model, !m.outputs.contains(selectedChannel) { selectedChannel = m.outputs.first ?? "Out0" }
            if selectedBand >= (s.peq[selectedChannel]?.count ?? 0) { selectedBand = 0 }
            presetExtrasSlots = deviceKey.map { extrasStore.slots(device: $0) } ?? []
            startKeepAlive()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func startKeepAlive() {
        keepAlive?.cancel()
        keepAlive = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1500))
                guard let self, !Task.isCancelled else { return }
                if self.isBusy || !self.pending.isEmpty || self.sender != nil { continue }
                do { try await self.device?.ping() } catch {
                    self.append(TrafficEntry(kind: .error, note: "keep-alive failed: \(error.localizedDescription)"))
                }
            }
        }
    }

    // MARK: Write enable

    /// Saves a snapshot of the state read from the device, then allows writes.
    func enableWrites() {
        guard let device, let model, hasFullRead else { errorMessage = "Read the device first."; return }
        do {
            let snap = DeviceSnapshot(proId: model.proId, modelName: model.name, note: "Automatic backup before enabling writes", state: state)
            lastSnapshotURL = try snap.save()
        } catch {
            errorMessage = "Could not save the backup snapshot, so writes stay off: \(error.localizedDescription)"
            return
        }
        Task {
            do { try await device.setWritesEnabled(true); writesEnabled = true } catch { errorMessage = error.localizedDescription }
        }
    }

    func disableWrites() {
        writesEnabled = false
        Task { try? await device?.setWritesEnabled(false) }
    }

    func exportSnapshot(to url: URL) {
        guard let model else { return }
        do {
            try DeviceSnapshot(proId: model.proId, modelName: model.name, note: "Exported from CodiaDSP", state: state).jsonData().write(to: url)
            lastSnapshotURL = url
        } catch { errorMessage = error.localizedDescription }
    }

    // MARK: Coalesced writes

    private func enqueue(_ key: String, _ op: @escaping @Sendable (CodiaDevice) async throws -> Void) {
        guard device != nil, model != nil else { return }
        if pending[key] == nil { pendingOrder.append(key) }
        pending[key] = op
        if sender == nil { sender = Task { await drain() } }
    }

    private func drain() async {
        while let key = pendingOrder.first, let device {
            pendingOrder.removeFirst()
            guard let op = pending.removeValue(forKey: key) else { continue }
            do { try await op(device) } catch {
                errorMessage = error.localizedDescription
                append(TrafficEntry(kind: .error, note: "\(key): \(error.localizedDescription)"))
            }
        }
        sender = nil
    }

    // MARK: Edits (all values clamped to the model's ranges before they are queued)

    func setGain(_ ch: String, _ v: GainValue) {
        guard let m = model, let a = m.address("GAIN", channel: ch) else { return }
        let c = m.clamped(gain: v); state.gains[ch] = c
        enqueue("gain.\(ch)") { try await $0.write(.gain(index: a.mdindex, pindex: 0, c)) }
    }

    func setDelay(_ ch: String, _ v: DelayValue) {
        guard let m = model, let a = m.address("DELAY", channel: ch) else { return }
        let c = m.clamped(delay: v); state.delays[ch] = c
        enqueue("delay.\(ch)") { try await $0.write(.delay(index: a.mdindex, pindex: 0, c)) }
    }

    func setPeqBand(_ ch: String, _ band: Int, _ b: PeqBand) {
        guard let m = model, let a = m.address("PEQ", channel: ch, band: band), state.peq[ch]?.indices.contains(band) == true else { return }
        let c = m.clamped(peq: b); state.peq[ch]![band] = c
        enqueue("peq.\(ch).\(band)") { try await $0.write(.peq(index: a.mdindex, pindex: 0, c)) }
    }

    /// Sets every band of a channel to 0 dB with one channel-PEQ frame.
    func flattenEq(_ ch: String) {
        guard let m = model, var bands = state.peq[ch] else { return }
        for i in bands.indices { bands[i].gainDb = 0; bands[i] = m.clamped(peq: bands[i]) }
        state.peq[ch] = bands
        for i in bands.indices { pending.removeValue(forKey: "peq.\(ch).\(i)") }
        let msg = ChannelPeqMessage(channel: UInt8(ch.dropFirst(3)) ?? 0, bands: bands)
        enqueue("peqall.\(ch)") { try await $0.writeChannelPeq(msg) }
    }

    func setCrossover(_ ch: String, high: Bool, _ v: CrossoverValue) {
        guard let m = model, let a = m.address(high ? "HPF" : "LPF", channel: ch) else { return }
        let c = m.clamped(crossover: v, high: high)
        if high { state.hpf[ch] = c } else { state.lpf[ch] = c }
        enqueue("\(high ? "hpf" : "lpf").\(ch)") { try await $0.write(.crossover(index: a.mdindex, c)) }
    }

    func setMaster(_ v: GainValue) {
        guard let m = model, let a = m.addresses("MCUGAIN").first else { return }
        let c = m.clamped(gain: v, module: "MCUGAIN"); state.master = c
        enqueue("master") { try await $0.write(.masterGain(index: a.mdindex, c)) }
    }

    func setBooster(_ name: String, _ db: Float) {
        guard let m = model, let a = m.address("BOOSTER", channel: name) else { return }
        let c = m.clamped(booster: db); state.boosters[name] = c
        enqueue("booster.\(name)") { try await $0.write(.booster(index: a.mdindex, db: c)) }
    }

    func setNoiseGate(_ g: DynamicsValue) {
        guard let m = model, let a = m.addresses("NG").first else { return }
        let c = m.clamped(noiseGate: g); state.noiseGate = c
        enqueue("ng") { try await $0.write(.noiseGate(index: a.mdindex, c)) }
    }

    func setRemoteOut(_ r: RemoteOutValue) {
        guard let m = model, let a = m.addresses("REMOUT").first else { return }
        let c = m.clamped(remoteOut: r); state.remoteOut = c
        enqueue("remout") { try await $0.write(.remoteOut(index: a.mdindex, c)) }
    }

    func setOutputMode(_ ch: String, _ o: OutputModeValue) {
        guard let m = model, let a = m.address("OUTMODE", channel: ch) else { return }
        let c = m.clamped(outputMode: o); state.outputModes[ch] = c
        enqueue("outmode.\(ch)") { try await $0.write(.outputMode(index: a.mdindex, c)) }
    }

    func setRoute(output: Int, input: Int, on: Bool) {
        guard let m = model, let a = m.addresses("MIXERS").first, var masks = state.mixers, masks.indices.contains(output) else { return }
        if on { masks[output] |= 1 << UInt16(input) } else { masks[output] &= ~(1 << UInt16(input)) }
        let c = m.clamped(mixers: masks); state.mixers = c
        enqueue("mixers") { try await $0.writeMixers(index: UInt8(a.mdindex), masks: c) }
    }

    // MARK: Presets

    /// Stores the DSP's preset, then keeps this Mac's copy of crossover, master and boosts for the same slot.
    func storePreset(slot: Int, name: String) {
        let n = String(name.prefix(20))
        let extras = McuPresetExtras(from: state)
        let key = deviceKey
        enqueue("store.\(slot)") { [weak self] dev in
            if try await dev.storePreset(slot: slot, name: n) {
                await MainActor.run {
                    guard let self else { return }
                    self.state.presetNames[slot] = n
                    self.state.presets?.validMask |= 1 << UInt32(slot)
                    self.state.presets?.currentPreset = UInt32(slot)
                    if let key {
                        do {
                            try self.extrasStore.save(extras, device: key, slot: slot)
                            self.presetExtrasSlots.insert(slot)
                        } catch {
                            self.errorMessage = "The preset was stored on the DSP, but its crossover, master and boost settings could not be saved on this Mac: \(error.localizedDescription)"
                        }
                    }
                }
            }
        }
    }

    /// Recalls the DSP's preset, reads the device again, then writes back this Mac's crossover / master / boost copy if there is one.
    func recallPreset(slot: Int) {
        enqueue("recall") { [weak self] dev in
            if try await dev.recallPreset(slot: slot) {
                await self?.readAll()
                await self?.applyPresetExtras(slot: slot)
            }
        }
    }

    private func applyPresetExtras(slot: Int) {
        guard let key = deviceKey, let e = extrasStore.extras(device: key, slot: slot) else { return }
        append(TrafficEntry(kind: .info, note: "restoring crossover, master and boosts saved with preset \(slot)"))
        for (ch, v) in e.hpf.sorted(by: { $0.key < $1.key }) where state.hpf[ch] != nil && state.hpf[ch] != v { setCrossover(ch, high: true, v) }
        for (ch, v) in e.lpf.sorted(by: { $0.key < $1.key }) where state.lpf[ch] != nil && state.lpf[ch] != v { setCrossover(ch, high: false, v) }
        if let m = e.master, state.master != nil, state.master != m { setMaster(m) }
        for (name, db) in e.boosters.sorted(by: { $0.key < $1.key }) where state.boosters[name] != nil && state.boosters[name] != db { setBooster(name, db) }
    }

    func setBootPreset(slot: Int) {
        enqueue("boot") { [weak self] dev in
            if try await dev.setBootPreset(slot: slot) { await MainActor.run { self?.state.presets?.bootPreset = UInt32(slot) } }
        }
    }
}
