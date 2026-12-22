import Foundation
import Testing
@testable import CodiaKit

@Suite("Tune files")
struct TuneFileTests {
    let catalog = ModelCatalog.shared
    var c6: ModelDefinition { catalog.model(153)! }

    @Test func windowsFileRoundTripsForEveryModel() throws {
        for m in catalog.models.values {
            let s = DeviceState.demo(for: m)
            let data = try TuneFile.windowsData(s, model: m)
            let f = try TuneFile.load(data)
            #expect(f.source == .windows && f.proId == m.proId && f.tunes.count == 1)
            var want = s
            want.presetNames = [:]           // names of the DSP's own presets are not part of a tune
            #expect(f.tunes[0].state == want, "ProId \(m.proId)")
        }
    }

    @Test func jsonRoundTripsWithoutTheSerial() throws {
        var s = DeviceState.demo(for: c6)
        s.info = DeviceInfo(proId: 153, devAddr: 0, version: "1", date: "", serial: "SECRET-SERIAL", headerProductID: 153, headerDevAddr: 0)
        let data = try TuneFile.jsonData(s, model: c6)
        #expect(!String(decoding: data, as: UTF8.self).contains("SECRET-SERIAL"))
        let f = try TuneFile.load(data)
        #expect(f.source == .json && TuneChanges(from: s, to: f.tunes[0].state).isEmpty)
    }

    @Test func automaticSnapshotsCanBeImported() throws {
        let snap = DeviceSnapshot(proId: 153, modelName: "C6BS", note: "Automatic backup", state: .demo(for: c6))
        #expect(try TuneFile.load(try snap.jsonData()).tunes[0].state == snap.state)
    }

    @Test func otherFilesAreRefused() throws {
        for d in [Data(), Data("hello".utf8), Data("{}".utf8), Data("{\"format\":\"x\"}".utf8), Data([0]), Data(repeating: 0, count: 500)] {
            #expect(throws: TuneFileError.self) { try TuneFile.load(d) }
        }
    }

    /// Cutting or corrupting a file must give an error or a tune, never a crash.
    @Test func damagedWindowsFilesNeverCrash() throws {
        let good = [UInt8](try TuneFile.windowsData(.demo(for: c6), model: c6))
        let end = good.lastIndex { $0 != 0 }!
        for n in stride(from: 0, to: end, by: 37) { #expect(throws: TuneFileError.self) { try TuneFile.load(Data(good[..<n])) } }
        var rng = SystemRandomNumberGenerator()
        for _ in 0 ..< 400 {
            var b = good
            for _ in 0 ..< Int.random(in: 1 ... 4, using: &rng) { b[Int.random(in: 0 ..< end, using: &rng)] = .random(in: 0 ... 255, using: &rng) }
            if let f = try? TuneFile.load(Data(b)), let m = catalog.model(f.proId) { for t in f.tunes { _ = m.clamped(tune: t.state) } }
        }
    }

    @Test func wrongShapeIsRefused() throws {
        var s = DeviceState.demo(for: c6)
        s.peq["Out0"]!.removeLast()
        #expect(throws: TuneFileError.self) { try TuneFile.windowsData(s, model: c6) }
        #expect(throws: TuneFileError.self) { try TuneFile.load(try TuneFile.jsonData(s, model: c6)) }
        s = .demo(for: c6)
        s.gains["Out9"] = GainValue()
        #expect(throws: TuneFileError.self) { try TuneFile.load(try TuneFile.jsonData(s, model: c6)) }
        s = .demo(for: c6)
        s.gains["Out0"]!.db = .nan
        #expect(throws: TuneFileError.self) { try TuneFile.load(try TuneFile.windowsData(s, model: c6)) }
    }

    @Test func outOfRangeValuesAreClampedAndNamed() throws {
        var s = DeviceState.demo(for: c6)
        s.gains["Out1"]!.db = 40
        s.delays["Out0"]!.ms = 99
        s.peq["Out0"]![13].gainDb = 6.4       // allowed: the Windows app's EQ faders reach ±15 dB
        s.peq["Out2"]![4].gainDb = -30
        let (t, adjusted) = c6.clamped(tune: try TuneFile.load(try TuneFile.windowsData(s, model: c6)).tunes[0].state)
        #expect(t.gains["Out1"]!.db == 6 && t.delays["Out0"]!.ms == 6 && t.peq["Out0"]![13].gainDb == 6.4 && t.peq["Out2"]![4].gainDb == -15)
        #expect(adjusted == ["CH3 EQ band 5", "CH1 delay", "CH2 level"])
    }

    @Test func changesNameOnlyWhatDiffers() {
        let a = DeviceState.demo(for: c6)
        #expect(TuneChanges(from: a, to: a).isEmpty)
        var b = a
        b.hpf["Out0"]!.fc += 10
        b.peq["Out1"]![2].gainDb += 1
        b.peq["Out1"]![5].bypass.toggle()
        b.master!.mute = true
        b.outputModes["Out0"]!.chn = 9        // the DSP's own numbering
        b.boosters["Bass"] = nil              // not in the file: keep what the DSP has
        let c = TuneChanges(from: a, to: b)
        #expect(c.hpf == ["Out0"] && c.peq == ["Out1": [2, 5]] && c.master && c.outputModes.isEmpty && c.boosters.isEmpty)
        #expect(c.lines.map(\.title) == ["High-pass", "EQ", "Master"])
    }

    /// Checks files saved by the Windows app itself. They are personal, so they aren't in the repository:
    /// CODIA_TUNES=~/Documents/Codia swift test
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CODIA_TUNES"] != nil))
    func realWindowsFilesAreReproduced() throws {
        let dir = URL(fileURLWithPath: NSString(string: ProcessInfo.processInfo.environment["CODIA_TUNES"]!).expandingTildeInPath)
        let files = (FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).filter { $0.pathExtension.hasSuffix("Set") }
        #expect(!files.isEmpty)
        for u in files {
            let data = try Data(contentsOf: u)
            let f = try TuneFile.load(data)
            let m = catalog.model(f.proId)!
            let mine = try TuneFile.windowsData(f.tunes[0].state, model: m)
            if let out = ProcessInfo.processInfo.environment["CODIA_TUNES_OUT"] { try mine.write(to: URL(fileURLWithPath: out).appendingPathComponent(u.lastPathComponent)) }
            // Everything but padding bytes and the leftover preset number of each entry, which the Windows app ignores on load.
            func meaning(_ d: Data) throws -> [Int32: NrbfDocument.Node] {
                try NrbfDocument([UInt8](d)).nodes.mapValues { n in
                    guard case .object(let t, let f) = n else { return n }
                    return .object(type: t, fields: f.filter { !$0.key.hasPrefix("Unused") && $0.key != "Pindex" })
                }
            }
            #expect(try meaning(mine) == meaning(data), "\(u.lastPathComponent)")
            let differing = zip(mine, data).count { $0 != $1 }
            #expect(mine.count == data.count && differing < 32, "\(u.lastPathComponent): \(differing) bytes differ")
            let (t, adjusted) = m.clamped(tune: f.tunes[0].state)
            #expect(adjusted.isEmpty, "\(u.lastPathComponent): \(adjusted)")
            #expect(TuneChanges(from: f.tunes[0].state, to: t).isEmpty)
        }
        print("checked \(files.count) Windows files")
    }
}
