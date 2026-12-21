import Foundation
import Testing
@testable import CodiaKit

/// Golden frames were produced by the original DevOpt.dll (FrameBuild.PackageFrame and friends), see tools/golden.
private let golden: [String: [UInt8]] = {
    let url = Bundle.module.url(forResource: "golden_frames", withExtension: "tsv")!
    var d: [String: [UInt8]] = [:]
    for line in try! String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
        let p = line.split(separator: "\t")
        d[String(p[0])] = [UInt8](hex: String(p[1]))!
    }
    return d
}()

private func f(_ fun: FunCode, _ payload: [UInt8], pid: UInt8 = 0x8D, addr: UInt8 = 0) -> [UInt8] {
    Frame(productID: pid, devAddr: addr, fun: fun, payload: payload).encoded()
}

@Suite struct GoldenFrames {
    @Test func allGoldenNamesCovered() { #expect(golden.count == 28) }

    @Test(arguments: [
        ("broadcast", f(.devInfoGet, [], pid: 0xFF, addr: 0xFF)),
        ("online_test", f(.onlineTest, OnlineTestMessage().bytes)),
        ("preset_info_get", f(.presetInfoGet, [])),
        ("gain_get_out0", f(.dspGet, ModuleMessage.gain(index: 1, pindex: 0, GainValue(db: 0, mute: false, phaseNormal: true)).bytes)),
        ("gain_set_out0", f(.dspSet, ModuleMessage.gain(index: 1, pindex: 0, GainValue(db: -3.5, mute: false, phaseNormal: true)).bytes)),
        ("gain_set_out5_mute", f(.dspSet, ModuleMessage.gain(index: 6, pindex: 0, GainValue(db: 6, mute: true, phaseNormal: false)).bytes)),
        ("delay_set_out1", f(.dspSet, ModuleMessage.delay(index: 8, pindex: 0, DelayValue(ms: 1.25, bypass: false)).bytes)),
        ("peq_set", f(.dspSet, ModuleMessage.peq(index: 14, pindex: 0, PeqBand(fc: 1000, gainDb: 2.5, q: 4.32)).bytes)),
        ("peq_get_preset2", f(.dspGet, ModuleMessage.peq(index: 15, pindex: 2, PeqBand(fc: 25, gainDb: 0, q: 4.32)).bytes)),
        ("hpf_set_out0", f(.mcuSet, ModuleMessage.crossover(index: 4, CrossoverValue(fc: 80, type: 3, bypass: false)).bytes)),
        ("lpf_get_out4", f(.mcuGet, ModuleMessage.crossover(index: 14, CrossoverValue(fc: 100, type: 3, bypass: false)).bytes)),
        ("mcugain_set", f(.mcuSet, ModuleMessage.masterGain(index: 3, GainValue(db: -10, mute: false, phaseNormal: true)).bytes)),
        ("mcuget_auxmode", f(.mcuGet, ModuleMessage.auxMode(index: 1, mode: 0).bytes)),
        ("ng_set", f(.mcuSet, ModuleMessage.noiseGate(index: 16, DynamicsValue(thresholdDb: -90, ratio: 100, hold: 0, attack: 45, release: 724, knee: 0)).bytes)),
        ("booster_set_bass", f(.mcuSet, ModuleMessage.booster(index: 19, db: 3).bytes)),
        ("remout_set", f(.mcuSet, ModuleMessage.remoteOut(index: 2, RemoteOutValue(onMs: 500, offMs: 1000)).bytes)),
        ("outmode_set_out0", f(.mcuSet, ModuleMessage.outputMode(index: 21, OutputModeValue(chn: 0, site: 0, side: 1, speaker: 7)).bytes)),
        ("delaymode_get", f(.dspGet, ModuleMessage.delayMode(index: 13, pindex: 0, DelayModeValue(mode: 0, px: 56, py: 109)).bytes)),
        ("preset_load_3", f(.presetLoad, U32Message(3).bytes)),
        ("preset_name_get_2", f(.presetNameGet, PresetNameMessage.request(slot: 2).bytes)),
        ("preset_save_2", f(.presetSave, PresetNameMessage(slot: 2, name: "My Tune").bytes)),
        ("preset_copy_2_flag2", f(.presetCopy, { var w = ByteWriter(); w.u32(2); w.u32(2); return w.data }())),
        ("boot_preset_set_2", f(.bootPresetSet, U32Message(2).bytes)),
        ("delays_get", f(.delaysGet, DelaysMessage(count: 6, delays: nil).bytes)),
        ("delays_set", f(.delaysSet, DelaysMessage(count: 6, delays: (0 ..< 6).map { DelayValue(ms: Float($0) * 0.5) }).bytes)),
        ("chnpeq_get_out2_3bands", f(.channelPeqGet, ChannelPeqMessage(channel: 2, bands: [
            PeqBand(fc: 100, gainDb: -1, q: 1.5), PeqBand(fc: 1000, gainDb: 0, q: 1.5), PeqBand(fc: 10000, gainDb: 1, q: 1.5)]).bytes)),
        ("mixers_get", f(.mcuGet, MixersMessage(index: 20, masks: nil).bytes)),
        ("mixers_set", f(.mcuSet, MixersMessage(index: 20, masks: [0b01, 0b10, 0b01, 0b10, 0b11, 0b11]).bytes)),
    ])
    func matchesOriginalSerializer(name: String, mine: [UInt8]) throws {
        let expected = try #require(golden[name], "missing golden frame \(name)")
        #expect(mine.hex == expected.hex, "\(name)")
        let decoded = try Frame.decode(expected)   // and the checksum verifies
        #expect(decoded.encoded() == expected)
    }

    /// Frames copied from the Windows app's own error log (database.dll, table Log).
    @Test func windowsLogFramesVerify() throws {
        let a = [UInt8](hex: "55 8D 00 02 02 00 00 00 00 00 00 00 00 00 00 00 FE FF FF FF")!
        let b = [UInt8](hex: "55 8D 00 12 02 00 00 00 01 00 00 00 00 00 00 00 FD FF FF FF")!
        #expect(try Frame.decode(a).fun == 2)
        #expect(try Frame.decode(b).fun == 18)
        #expect(f(.mcuGet, ModuleMessage.auxMode(index: 1, mode: 0).bytes) == b)
    }
}

@Suite struct Framing {
    @Test func badChecksumRejected() {
        var b = golden["gain_set_out0"]!
        b[10] ^= 0x01
        #expect(throws: Frame.DecodeError.badChecksum) { try Frame.decode(b) }
    }

    @Test func chunkingPadsToReportSize() throws {
        #expect(golden["chnpeq_get_out2_3bands"]!.count == 64)   // exactly one report
        let enc = f(.channelPeqGet, ChannelPeqMessage(channel: 0, bands: (0 ..< 5).map { PeqBand(fc: UInt32(100 * ($0 + 1))) }).bytes)
        #expect(enc.count == 96)
        let reps = Frame.reports(for: enc, reportSize: 64)
        try #require(reps.count == 2)
        #expect(reps.allSatisfy { $0.count == 64 })
        #expect(Array(reps.joined().prefix(enc.count)) == enc)
        #expect(reps[1].suffix(32).allSatisfy { $0 == 0 })
    }

    @Test func assemblerReassemblesMultiReportFrame() throws {
        // A 31-band PEQ frame is 8 + 500 + 4 = 512 bytes = 8 reports.
        let bands = (0 ..< 31).map { PeqBand(fc: UInt32(20 + $0 * 100), gainDb: Float($0 % 5) - 2, q: 2) }
        let enc = f(.channelPeqGet, ChannelPeqMessage(channel: 0, bands: bands).bytes)
        #expect(enc.count == 512)
        var a = FrameAssembler()
        var result: FrameAssembler.Event?
        for r in Frame.reports(for: enc, reportSize: 64) { if let e = a.feed(r) { result = e } }
        guard case .frame(let fr)? = result else { Issue.record("no frame"); return }
        #expect(try ChannelPeqMessage.decode(fr.payload).bands == bands)
    }

    @Test func assemblerSkipsLeadingGarbage() {
        var r = [UInt8](repeating: 0, count: 64)
        let enc = golden["preset_load_3"]!
        r.replaceSubrange(3 ..< 3 + enc.count, with: enc)
        var a = FrameAssembler()
        guard case .frame(let fr)? = a.feed(r) else { Issue.record("no frame"); return }
        #expect(fr.fun == 11)
    }

    @Test func forbiddenAndWriteSetsAreDisjoint() {
        #expect(FunCode.readOnly.isDisjoint(with: FunCode.writes))
        #expect(FunCode.forbidden.isDisjoint(with: FunCode.writes))
        #expect(FunCode.forbidden.isDisjoint(with: FunCode.readOnly))
        #expect(FunCode.forbidden.contains(.mcuExpSet))
    }
}
