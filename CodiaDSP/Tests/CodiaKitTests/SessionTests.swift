import Foundation
import Testing
@testable import CodiaKit

@Suite struct Models {
    @Test func catalogLoadsAllTenModels() {
        let c = ModelCatalog.shared
        #expect(c.models.count == 10)
        let a6 = c.model(141)!
        #expect(a6.name == "A6BS")
        #expect(a6.outputs == ["Out0", "Out1", "Out2", "Out3", "Out4", "Out5"])
        #expect(a6.peqBands("Out2").count == 31)
        #expect(a6.crossoverTypeNames.count == 16)
        #expect(a6.crossoverTypeNames[3] == "ButterWorth_24dB/Oct")
        #expect(a6.param("GAIN", "Gain")?.max == 15)
        #expect(c.model(142)!.peqBands("Out4").count == 9)
    }

    @Test func clampingUsesDatabaseRanges() {
        let m = ModelCatalog.shared.model(141)!
        #expect(m.clamped(gain: GainValue(db: 40)).db == 15)
        #expect(m.clamped(gain: GainValue(db: -99)).db == -60)
        #expect(m.clamped(delay: DelayValue(ms: 100)).ms == 25)
        let b = m.clamped(peq: PeqBand(fc: 5, gainDb: 20, q: 99, type: 2))
        #expect(b.fc == 20 && b.gainDb == 6 && b.q == 15 && b.type == 0)
        #expect(m.clamped(crossover: CrossoverValue(fc: 50_000, type: 200, bypass: false), high: true) == CrossoverValue(fc: 22000, type: 15, bypass: false))
        #expect(m.clamped(mixers: [0xFFFF, 0, 0, 0, 0, 0, 0xFF]) == [0x0F, 0, 0, 0, 0, 0])
    }
}

actor Log { var entries: [TrafficEntry] = []; func add(_ e: TrafficEntry) { entries.append(e) } }

@Suite struct Session {
    func make(_ proId: UInt8 = 141) -> (CodiaDevice, SimulatedTransport, Log) {
        let sim = SimulatedTransport(model: ModelCatalog.shared.model(proId)!)
        let log = Log()
        let dev = CodiaDevice(transport: sim, log: { e in Task { await log.add(e) } })
        return (dev, sim, log)
    }

    @Test func discoverAndReadAll() async throws {
        let (dev, sim, _) = make()
        let info = try await dev.discover()
        #expect(info.proId == 141)
        let s = try await dev.readAll()
        #expect(s.gains.count == 6)
        #expect(s.peq["Out5"]?.count == 31)
        #expect(s.hpf["Out4"]?.fc == 25)
        #expect(s.presetNames[2] == "Sim tune")
        #expect(s.mixers?.count == 6)
        #expect(sim.writesReceived.isEmpty, "a full read must not send any write")
        #expect(sim.framesReceived.allSatisfy { FunCode.readOnly.contains($0.funCode!) })
    }

    @Test func writesAreDryRunByDefault() async throws {
        let (dev, sim, _) = make()
        _ = try await dev.discover()
        let sent = try await dev.write(.gain(index: 1, pindex: 0, GainValue(db: -6)))
        #expect(sent == false)
        #expect(sim.writesReceived.isEmpty)

        try await dev.setWritesEnabled(true)
        #expect(try await dev.write(.gain(index: 1, pindex: 0, GainValue(db: -6))))
        #expect(sim.writesReceived.count == 1)
        #expect(sim.state.gains["Out0"]?.db == -6)
    }

    @Test func forbiddenCommandsNeverLeave() async throws {
        let (dev, sim, _) = make()
        _ = try await dev.discover()
        try await dev.setWritesEnabled(true)
        for fun in FunCode.forbidden {
            await #expect(throws: CodiaError.forbiddenCommand(fun.rawValue)) { try await dev.send(fun, payload: [0, 0, 0, 0]) }
        }
        #expect(sim.framesReceived.allSatisfy { !FunCode.forbidden.contains($0.funCode!) })
    }

    @Test func writesRefusedBeforeDiscovery() async throws {
        let (dev, _, _) = make()
        await #expect(throws: CodiaError.notDiscovered) { try await dev.setWritesEnabled(true) }
        await #expect(throws: CodiaError.notDiscovered) { try await dev.write(.gain(index: 1, pindex: 0, GainValue())) }
    }

    @Test func unknownModelBlocksWrites() async throws {
        // A catalog without ProId 141 makes the simulated A6BS "unknown".
        let full = ModelCatalog.shared
        let partial = ModelCatalog(models: full.models.filter { $0.key != 141 })
        let sim = SimulatedTransport(model: full.model(141)!)
        let dev = CodiaDevice(transport: sim, catalog: partial)
        _ = try await dev.discover()
        await #expect(throws: CodiaError.unknownModel(141)) { try await dev.setWritesEnabled(true) }
        await #expect(throws: CodiaError.unknownModel(141)) { try await dev.readAll() }
    }

    @Test func retriesOnceThenTimesOut() async throws {
        let (dev, sim, _) = make()
        _ = try await dev.discover()
        sim.dropNext = 1
        try await dev.ping()                       // first attempt dropped, retry answered
        sim.dropNext = 2
        await #expect(throws: CodiaError.timeout(fun: 2)) { try await dev.ping() }
    }

    @Test func presetSlotGuards() async throws {
        let (dev, sim, _) = make()
        _ = try await dev.discover()
        try await dev.setWritesEnabled(true)
        await #expect(throws: CodiaError.self) { try await dev.storePreset(slot: 1, name: "x") }
        #expect(try await dev.storePreset(slot: 3, name: "Bass heavy"))
        #expect(sim.state.presetNames[3] == "Bass heavy")
        #expect(try await dev.readPresetName(slot: 3) == "Bass heavy")
    }

    @Test func simulatorRecallRestoresWhatWasStored() async throws {
        let (dev, sim, _) = make()
        _ = try await dev.discover()
        try await dev.setWritesEnabled(true)
        let n = sim.model.outputs.count
        let stored = (0 ..< n).map { DelayValue(ms: Float($0) * 0.5) }
        try await dev.writeDelays(stored)
        #expect(try await dev.storePreset(slot: 3, name: "Stored"))
        try await dev.writeDelays(Array(repeating: DelayValue(ms: 7), count: n))
        #expect(try await dev.readDelays(count: n).map(\.ms) == Array(repeating: 7, count: n))
        #expect(try await dev.recallPreset(slot: 3))
        #expect(try await dev.readDelays(count: n).map(\.ms) == stored.map(\.ms))
    }

    @Test func snapshotRoundTrips() throws {
        let m = ModelCatalog.shared.model(141)!
        let snap = DeviceSnapshot(proId: 141, modelName: m.name, note: "test", state: .defaults(for: m))
        let back = try DeviceSnapshot.load(try snap.jsonData())
        #expect(back.state == snap.state)
    }
}

@Suite struct Response {
    @Test func peakingBandHitsItsGainAtCentre() {
        let b = PeqBand(fc: 1000, gainDb: 6, q: 2)
        #expect(abs(FilterResponse.peakingDb(b, at: 1000) - 6) < 0.05)
        #expect(abs(FilterResponse.peakingDb(b, at: 50)) < 0.1)
    }

    @Test func crossoverCornersAndSlopes() {
        let bw4 = CrossoverValue(fc: 100, type: 3, bypass: false)
        #expect(abs(FilterResponse.crossoverDb(bw4, typeName: "ButterWorth_24dB/Oct", high: true, at: 100) + 3.01) < 0.05)
        #expect(abs(FilterResponse.crossoverDb(bw4, typeName: "Linkwitz_24dB/Oct", high: false, at: 100) + 6.02) < 0.05)
        #expect(abs(FilterResponse.crossoverDb(bw4, typeName: "Bessel_24dB/Oct", high: false, at: 100) + 3.01) < 0.1)
        // one octave above a 24 dB/oct BW low-pass corner, far region: ~-24 dB/oct
        let a = FilterResponse.crossoverDb(bw4, typeName: "ButterWorth_24dB/Oct", high: false, at: 1600)
        let b = FilterResponse.crossoverDb(bw4, typeName: "ButterWorth_24dB/Oct", high: false, at: 3200)
        #expect(abs((b - a) + 24) < 0.5)
    }
}

@Suite("Demo tune")
struct DemoTuneTests {
    @Test func demoTuneIsInsideEveryModelsRanges() {
        for m in ModelCatalog.shared.models.values {
            let s = DeviceState.demo(for: m)
            for ch in m.outputs {
                if let g = s.gains[ch] { #expect(m.clamped(gain: g) == g, "gain \(m.proId) \(ch)") }
                if let d = s.delays[ch] { #expect(m.clamped(delay: d) == d, "delay \(m.proId) \(ch)") }
                if let h = s.hpf[ch] { #expect(m.clamped(crossover: h, high: true) == h, "hpf \(m.proId) \(ch)") }
                if let l = s.lpf[ch] { #expect(m.clamped(crossover: l, high: false) == l, "lpf \(m.proId) \(ch)") }
                for b in s.peq[ch] ?? [] { #expect(m.clamped(peq: b) == b, "peq \(m.proId) \(ch)") }
            }
            if let x = s.mixers { #expect(m.clamped(mixers: x) == x) }
        }
    }
}

@Suite("Preset extras")
struct PresetExtrasTests {
    @Test func storeRoundTripsPerDeviceAndSlot() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("extras-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let m = ModelCatalog.shared.model(141)!
        var s = DeviceState.demo(for: m)
        s.boosters["Bass"] = 2.3
        let store = PresetExtrasStore(url: url)
        let e = McuPresetExtras(from: s, at: Date(timeIntervalSince1970: 1_800_000_000))
        try store.save(e, device: "141-AAA", slot: 3)
        #expect(store.extras(device: "141-AAA", slot: 3) == e)
        #expect(store.extras(device: "141-BBB", slot: 3) == nil)
        #expect(store.slots(device: "141-AAA") == [3])
        #expect(e.hpf == s.hpf && e.lpf == s.lpf && e.master == s.master)
    }

    @Test func boosterKeepsTenthsInsideTheRange() {
        let m = ModelCatalog.shared.model(141)!
        #expect(m.clamped(booster: 2.34) == 2.3)
        #expect(m.clamped(booster: 9) == 6)
        #expect(m.clamped(booster: -7.5) == -6)
    }
}

@Suite struct ToneControlTests {
    @Test func shelvesAndPeakActWhereLabelled() {
        #expect(abs(ToneControl.bass.db(gain: 6, at: 25) - 6) < 0.3)
        #expect(abs(ToneControl.bass.db(gain: 6, at: 5000)) < 0.1)
        #expect(abs(ToneControl.treble.db(gain: -4, at: 18000) + 4) < 0.4)
        #expect(abs(ToneControl.treble.db(gain: -4, at: 200)) < 0.1)
        #expect(abs(ToneControl.mid.db(gain: 3, at: 1000) - 3) < 0.01)
        #expect(ToneControl.mid.db(gain: 0, at: 1000) == 0)
        #expect(EqRegion.of(50) == .sub && EqRegion.of(120) == .midBass && EqRegion.of(1000) == .mid && EqRegion.of(3500) == .midHigh && EqRegion.of(12000) == .treble)
    }
}
