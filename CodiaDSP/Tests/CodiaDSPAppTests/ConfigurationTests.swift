import CodiaKit
import Foundation
import Testing
@testable import CodiaDSPApp

/// Import, export and dry run through the app's own controller, against the simulated DSP.
@MainActor @Suite("Configuration files in the app")
struct ConfigurationTests {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("codia-\(UUID().uuidString)")
    let m = ModelCatalog.shared.model(153)!

    func connected() async throws -> DeviceController {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let c = DeviceController(backupDirectory: dir.appendingPathComponent("backups"), extrasStore: PresetExtrasStore(url: dir.appendingPathComponent("extras.json")))
        c.connectSimulator(proId: 153)
        try await wait { c.hasFullRead && !c.isBusy }
        return c
    }

    func wait(_ done: () -> Bool) async throws {
        for _ in 0 ..< 500 { if done() { return }; try await Task.sleep(for: .milliseconds(10)) }
        Issue.record("timed out")
    }

    /// A tune that differs from the simulator's in every part a C6BS has.
    func otherTune() -> DeviceState {
        var s = DeviceState.demo(for: m)
        s.hpf["Out0"]!.fc = 360
        s.lpf["Out4"]!.fc = 75
        s.peq["Out0"]![13].gainDb = 6.4
        s.peq["Out2"] = s.peq["Out2"]!.map { var b = $0; b.gainDb = -2.5; b.q = 4; return b }
        s.delays["Out1"]!.ms = 4.366
        s.gains["Out4"] = GainValue(db: -12, mute: false, phaseNormal: false)
        s.outputModes["Out5"] = OutputModeValue(chn: 0, site: 0, side: 0, speaker: 0)
        s.boosters["Bass"] = 1
        s.master!.db = -3
        s.noiseGate!.thresholdDb = -80
        s.remoteOut = RemoteOutValue(onMs: 2000, offMs: 20)
        s.delayMode!.mode = 1
        s.auxMode = 1
        return s
    }

    func file(_ s: DeviceState, _ name: String = "tune.C6BSSet", model: ModelDefinition? = nil) throws -> URL {
        let u = dir.appendingPathComponent(name)
        try TuneFile.windowsData(s, model: model ?? m).write(to: u)
        return u
    }

    @Test func importInDryRunStaysOnScreenUntilWritesAreTurnedOn() async throws {
        let c = try await connected()
        let before = c.state, want = otherTune()
        c.openConfiguration(try file(want))
        let plan = try #require(c.importPlan)
        #expect(c.state == before, "opening a file changes nothing")
        c.importConfiguration(plan.file.tunes[0].state, fileName: plan.fileName)
        #expect(c.errorMessage == nil && TuneChanges(from: c.state, to: want).isEmpty)
        try await wait { c.log.contains { $0.kind == .dryRun } }
        #expect(!c.unsentChanges.isEmpty)

        // The backup made when writes go on is what the DSP holds, not the imported tune on screen.
        c.enableWrites(sendEdits: true)
        let backup = try TuneFile.load(try Data(contentsOf: try #require(c.lastSnapshotURL))).tunes[0].state
        #expect(TuneChanges(from: backup, to: before).isEmpty)
        try await wait { c.writesEnabled && c.isIdle }
        await c.readAll()
        #expect(TuneChanges(from: c.state, to: want).isEmpty, "\(TuneChanges(from: c.state, to: want).lines)")
        #expect(c.errorMessage == nil)
    }

    @Test func dryRunEditsCanBeDropped() async throws {
        let c = try await connected()
        let before = c.state
        c.openConfiguration(try file(otherTune()))
        c.importConfiguration(try #require(c.importPlan).file.tunes[0].state, fileName: "tune")
        c.enableWrites(sendEdits: false)
        try await wait { c.writesEnabled && c.isIdle }
        #expect(TuneChanges(from: c.state, to: before).isEmpty)
        await c.readAll()
        #expect(TuneChanges(from: c.state, to: before).isEmpty)
    }

    @Test func importWithWritesOnReachesTheDSPAndBacksUpFirst() async throws {
        let c = try await connected()
        let before = c.state, want = otherTune()
        c.enableWrites(sendEdits: false)
        try await wait { c.writesEnabled }
        c.openConfiguration(try file(want))
        c.importConfiguration(try #require(c.importPlan).file.tunes[0].state, fileName: "tune")
        try await wait { c.notice != nil }
        await c.readAll()
        #expect(TuneChanges(from: c.state, to: want).isEmpty)
        let backup = try TuneFile.load(try Data(contentsOf: try #require(c.lastSnapshotURL))).tunes[0].state
        #expect(TuneChanges(from: backup, to: before).isEmpty)
    }

    @Test func exportThenImportGivesTheSameTune() async throws {
        let c = try await connected()
        for name in ["a.C6BSSet", "a.json"] {
            let u = dir.appendingPathComponent(name)
            c.exportConfiguration(to: u)
            let f = try TuneFile.load(try Data(contentsOf: u))
            #expect(f.source == (name.hasSuffix("json") ? .json : .windows))
            #expect(TuneChanges(from: c.state, to: f.tunes[0].state).isEmpty)
        }
    }

    @Test func wrongModelAndWrongFileAreRefused() async throws {
        let c = try await connected()
        let before = c.state, a6 = ModelCatalog.shared.model(141)!
        c.openConfiguration(try file(.demo(for: a6), "x.A6BSSet", model: a6))
        #expect(c.importPlan == nil && c.errorMessage?.contains("A6BS") == true)
        let junk = dir.appendingPathComponent("junk.C6BSSet")
        try Data("not a tune".utf8).write(to: junk)
        c.openConfiguration(junk)
        #expect(c.importPlan == nil && c.errorMessage != nil && c.state == before)
    }
}
