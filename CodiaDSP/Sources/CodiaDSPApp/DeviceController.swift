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
    /// What the DSP itself holds, as of the last read. It differs from `state` after edits made in dry run.
    private var deviceState = DeviceState()
    var hasFullRead = false
    var isBusy = false
    var progress: (done: Int, total: Int) = (0, 0)
    var writesEnabled = false
    var lastSnapshotURL: URL?
    var errorMessage: String?
    /// Good news, shown the same way as `errorMessage` and cleared after a few seconds.
    private(set) var notice: String?
    /// A tune file that has been read and checked, waiting for the user to confirm.
    var importPlan: ImportPlan?
    var log: [TrafficEntry] = []
    var transportDescription = ""
    /// UI selection shared by the console panels (EQ, crossover and the car view follow it).
    var selectedChannel = "Out0"
    var selectedBand = 0
    /// Preset slots for which this Mac holds crossover / master / boost settings (see `McuPresetExtras`).
    var presetExtrasSlots: Set<Int> = []
    private let extrasStore: PresetExtrasStore
    private let backupDirectory: URL
    private var deviceKey: String? { state.info.map(PresetExtrasStore.deviceKey) }

    private var device: CodiaDevice?
    private var pending: [String: @Sendable (CodiaDevice) async throws -> Void] = [:]
    private var pendingOrder: [String] = []
    private var sender: Task<Void, Never>?
    private var keepAlive: Task<Void, Never>?

    init(backupDirectory: URL = DeviceSnapshot.defaultDirectory, extrasStore: PresetExtrasStore = PresetExtrasStore()) {
        self.backupDirectory = backupDirectory
        self.extrasStore = extrasStore
    }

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
        deviceState = DeviceState()
        importPlan = nil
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
            deviceState = s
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

    /// Settings changed on screen during dry run, which the DSP doesn't have.
    var unsentChanges: TuneChanges {
        hasFullRead && !writesEnabled ? TuneChanges(from: deviceState, to: state) : TuneChanges(from: state, to: state)
    }

    /// Saves a snapshot of what the DSP holds, then allows writes. Edits made during dry run are sent or dropped,
    /// so the screen and the DSP agree from here on.
    func enableWrites(sendEdits: Bool) {
        guard let device, hasFullRead, saveBackup(deviceState, note: "Automatic backup before enabling writes", orElse: "writes stay off") else { return }
        pending.removeAll(); pendingOrder.removeAll()
        Task {
            do {
                try await device.setWritesEnabled(true)
                let wanted = state
                writesEnabled = true
                state = deviceState
                if sendEdits { apply(wanted) }
            } catch { errorMessage = error.localizedDescription }
        }
    }

    func disableWrites() {
        writesEnabled = false
        deviceState = state
        Task { try? await device?.setWritesEnabled(false) }
    }

    private func saveBackup(_ s: DeviceState, note: String, orElse consequence: String) -> Bool {
        guard let model else { return false }
        do {
            lastSnapshotURL = try DeviceSnapshot(proId: model.proId, modelName: model.name, note: note, state: s).save(in: backupDirectory)
            return true
        } catch {
            errorMessage = "Could not save a backup, so \(consequence): \(error.localizedDescription)"
            return false
        }
    }

    private func show(notice text: String) {
        notice = text
        Task { try? await Task.sleep(for: .seconds(8)); if notice == text { notice = nil } }
    }
    func dismissNotice() { notice = nil }

    // MARK: Configuration files

    struct ImportPlan: Identifiable {
        let id = UUID()
        let fileName: String
        let file: TuneFile
    }

    var canUseFiles: Bool { hasFullRead && !isBusy }

    /// Writes the settings on screen. `.json` gives this app's format, anything else the Windows app's.
    func exportConfiguration(to url: URL) {
        guard let model, hasFullRead else { return }
        do {
            let json = url.pathExtension.lowercased() == "json"
            try (json ? TuneFile.jsonData(state, model: model) : TuneFile.windowsData(state, model: model)).write(to: url, options: .atomic)
            show(notice: "Exported \(url.lastPathComponent).")
        } catch { errorMessage = "Export failed: \(error.localizedDescription)" }
    }

    /// Reads and checks a file. Nothing changes until `importConfiguration` is called from the confirmation sheet.
    func openConfiguration(_ url: URL) {
        guard let model, canUseFiles else { errorMessage = "Connect and read the DSP before importing a configuration."; return }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 8 << 20 else { throw TuneFileError.notATune }
            let file = try TuneFile.load(try Data(contentsOf: url))
            guard file.proId == model.proId else {
                let same = file.modelName == model.name
                throw TuneFileError.wrongModel(file: same ? "\(file.modelName) (ProId \(file.proId))" : file.modelName, device: same ? "\(model.name) (ProId \(model.proId))" : model.name)
            }
            errorMessage = nil
            importPlan = ImportPlan(fileName: url.lastPathComponent, file: file)
        } catch { errorMessage = error.localizedDescription }
    }

    /// Applies a tune the user confirmed. In dry run it only changes the screen, like any other edit.
    func importConfiguration(_ tune: DeviceState, fileName: String) {
        guard hasFullRead, saveBackup(state, note: "Automatic backup before importing \(fileName)", orElse: "nothing was imported") else { return }
        errorMessage = nil
        apply(tune)
        if writesEnabled {
            enqueue("import.done") { [weak self] _ in
                await MainActor.run { if let self, self.errorMessage == nil { self.show(notice: "Imported \(fileName) and sent it to the DSP.") } }
            }
        } else {
            show(notice: "Imported \(fileName) on screen only. Turn writes on to send it to the DSP.")
        }
    }

    /// Sends only what differs, filters before levels and the master last, so a new level never plays through an old crossover.
    private func apply(_ wanted: DeviceState) {
        guard let m = model else { return }
        let t = m.clamped(tune: wanted).state
        let d = TuneChanges(from: state, to: t)
        for ch in d.hpf { setCrossover(ch, high: true, t.hpf[ch]!) }
        for ch in d.lpf { setCrossover(ch, high: false, t.lpf[ch]!) }
        for (ch, bands) in d.peq.sorted(by: { $0.key < $1.key }) {
            if bands.count == 1 { setPeqBand(ch, bands[0], t.peq[ch]![bands[0]]) } else { setChannelEq(ch, t.peq[ch]!) }
        }
        for ch in d.delays { setDelay(ch, t.delays[ch]!) }
        if d.delayMode, let v = t.delayMode, let a = m.addresses("DELAYMODE").first {
            state.delayMode = v
            enqueue("delaymode") { try await $0.write(.delayMode(index: a.mdindex, pindex: 0, v)) }
        }
        if d.routing, let v = t.mixers, let a = m.addresses("MIXERS").first {
            state.mixers = v
            enqueue("mixers") { try await $0.writeMixers(index: UInt8(a.mdindex), masks: v) }
        }
        if d.inputMode, let v = t.inputMode, let a = m.addresses("IN_MODE").first {
            state.inputMode = v
            enqueue("inmode") { try await $0.write(.inputMode(index: a.mdindex, mode: v)) }
        }
        if d.auxMode, let v = t.auxMode, let a = m.addresses("AUXMODE").first {
            state.auxMode = v
            enqueue("auxmode") { try await $0.write(.auxMode(index: a.mdindex, mode: v)) }
        }
        if d.noiseGate, let v = t.noiseGate { setNoiseGate(v) }
        if d.remoteOut, let v = t.remoteOut { setRemoteOut(v) }
        for ch in d.outputModes {
            var v = t.outputModes[ch]!
            v.chn = state.outputModes[ch]?.chn ?? v.chn
            setOutputMode(ch, v)
        }
        for ch in d.gains { setGain(ch, t.gains[ch]!) }
        for n in d.boosters { setBooster(n, t.boosters[n]!) }
        if d.master, let v = t.master { setMaster(v) }
    }

    // MARK: Coalesced writes

    var isIdle: Bool { sender == nil && pending.isEmpty }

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
        guard var bands = state.peq[ch] else { return }
        for i in bands.indices { bands[i].gainDb = 0 }
        setChannelEq(ch, bands)
    }

    /// Replaces every band of a channel with one frame.
    private func setChannelEq(_ ch: String, _ new: [PeqBand]) {
        guard let m = model, state.peq[ch]?.count == new.count else { return }
        let bands = new.map { m.clamped(peq: $0) }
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
