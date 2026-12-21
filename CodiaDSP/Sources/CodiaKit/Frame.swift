import Foundation

// Wire framing for the Codia/DP680C HID protocol. See PROTOCOL.md §2.
//
//   0x55 | ProductID | DevAddr | FunIndex | u32 wordCount | payload (4·wordCount) | u32 checksum
//
// checksum = -(wordCount + Σ payload words) mod 2^32, all little-endian.

public enum FunCode: UInt8, CaseIterable, Sendable {
    case ack = 1
    case onlineTest = 2
    case devInfoGet = 3
    case dspGet = 5
    case dspSet = 6
    case presetInfoGet = 7
    case bootPresetSet = 8
    case presetNameGet = 9
    case presetSave = 10
    case presetLoad = 11
    case presetDelete = 12
    case presetCopy = 13
    case channelPeqGet = 14
    case channelPeqSet = 15
    case eqReset = 16
    case eqBypassAll = 17
    case mcuGet = 18
    case mcuSet = 19
    case delaysGet = 20
    case delaysSet = 21
    case mcuExpSet = 22
    case mcuExpGet = 23

    /// Commands that only read state. Allowed in every mode.
    public static let readOnly: Set<FunCode> = [.onlineTest, .devInfoGet, .dspGet, .presetInfoGet, .presetNameGet,
                                                .channelPeqGet, .mcuGet, .delaysGet]
    /// Commands that change the device. Sent only when writes are enabled.
    public static let writes: Set<FunCode> = [.dspSet, .bootPresetSet, .presetSave, .presetLoad, .channelPeqSet,
                                              .eqReset, .eqBypassAll, .mcuSet, .delaysSet]
    /// Never sent by this app (firmware/expansion, delete, bulk copy). See PROTOCOL.md §7.
    public static let forbidden: Set<FunCode> = [.ack, .presetDelete, .presetCopy, .mcuExpSet, .mcuExpGet]

    public var isWrite: Bool { FunCode.writes.contains(self) }

    /// Reply timeout and whether the Windows app retries once (UsbDataSend.Send).
    public var timeout: Duration {
        switch self {
        case .devInfoGet: return .milliseconds(150)
        case .onlineTest: return .milliseconds(300)
        case .presetLoad: return .milliseconds(3000)
        case .presetCopy, .mcuExpSet: return .milliseconds(5000)
        default: return .milliseconds(750)
        }
    }
    public var retries: Int {
        switch self {
        case .devInfoGet, .presetLoad, .presetCopy, .mcuExpSet: return 0
        default: return 1
        }
    }
}

public struct Frame: Equatable, Sendable {
    public static let sync: UInt8 = 0x55
    public static let headerSize = 8

    public var productID: UInt8
    public var devAddr: UInt8
    public var fun: UInt8
    public var payload: [UInt8]

    public init(productID: UInt8, devAddr: UInt8, fun: UInt8, payload: [UInt8]) {
        self.productID = productID; self.devAddr = devAddr; self.fun = fun; self.payload = payload
    }
    public init(productID: UInt8, devAddr: UInt8, fun: FunCode, payload: [UInt8]) {
        self.init(productID: productID, devAddr: devAddr, fun: fun.rawValue, payload: payload)
    }

    public var funCode: FunCode? { FunCode(rawValue: fun) }

    public static func checksum(payload: [UInt8]) -> UInt32 {
        precondition(payload.count % 4 == 0, "payload must be whole 32-bit words")
        var sum = UInt32(payload.count / 4)
        var i = 0
        while i < payload.count {
            sum &+= UInt32(payload[i]) | UInt32(payload[i + 1]) << 8 | UInt32(payload[i + 2]) << 16 | UInt32(payload[i + 3]) << 24
            i += 4
        }
        return ~sum &+ 1
    }

    public func encoded() -> [UInt8] {
        var w = ByteWriter()
        w.u8(Frame.sync); w.u8(productID); w.u8(devAddr); w.u8(fun)
        w.u32(UInt32(payload.count / 4))
        w.bytes(payload)
        w.u32(Frame.checksum(payload: payload))
        return w.data
    }

    public enum DecodeError: Error, Equatable { case tooShort, badSync, truncated, badChecksum, unalignedPayload }

    /// Decodes one complete frame (trailing bytes beyond the frame are ignored).
    public static func decode(_ b: [UInt8]) throws -> Frame {
        guard b.count >= 12 else { throw DecodeError.tooShort }
        guard b[0] == sync else { throw DecodeError.badSync }
        let words = Int(UInt32(b[4]) | UInt32(b[5]) << 8 | UInt32(b[6]) << 16 | UInt32(b[7]) << 24)
        let total = headerSize + words * 4 + 4
        guard words < 4096, b.count >= total else { throw DecodeError.truncated }
        let payload = Array(b[headerSize ..< headerSize + words * 4])
        let ck = UInt32(b[total - 4]) | UInt32(b[total - 3]) << 8 | UInt32(b[total - 2]) << 16 | UInt32(b[total - 1]) << 24
        guard ck == checksum(payload: payload) else { throw DecodeError.badChecksum }
        return Frame(productID: b[1], devAddr: b[2], fun: b[3], payload: payload)
    }

    /// Splits an encoded frame into HID output reports of `reportSize` bytes (report ID not included),
    /// zero-padding the last one, exactly as SpecifiedDevice.WriteData does.
    public static func reports(for encoded: [UInt8], reportSize: Int) -> [[UInt8]] {
        precondition(reportSize > 0)
        var out: [[UInt8]] = []
        var i = 0
        while i < encoded.count {
            var chunk = Array(encoded[i ..< min(i + reportSize, encoded.count)])
            if chunk.count < reportSize { chunk += [UInt8](repeating: 0, count: reportSize - chunk.count) }
            out.append(chunk)
            i += reportSize
        }
        return out
    }
}

/// Reassembles frames from a stream of input reports (UsbDataSend.usb_OnDataRecieved).
public struct FrameAssembler: Sendable {
    private var buffer: [UInt8] = []
    public init() {}

    public mutating func reset() { buffer.removeAll(keepingCapacity: true) }

    public enum Event: Equatable { case frame(Frame), error(Frame.DecodeError, raw: [UInt8]) }

    /// Feed one input report (without report ID). Returns a completed frame or a framing error, if any.
    public mutating func feed(_ report: [UInt8]) -> Event? {
        if buffer.isEmpty {
            guard let start = report.firstIndex(of: Frame.sync) else { return nil }
            buffer.append(contentsOf: report[start...])
        } else {
            buffer.append(contentsOf: report)
        }
        guard buffer.count >= Frame.headerSize else { return nil }
        let words = Int(UInt32(buffer[4]) | UInt32(buffer[5]) << 8 | UInt32(buffer[6]) << 16 | UInt32(buffer[7]) << 24)
        guard words < 4096 else {
            let raw = buffer; reset(); return .error(.truncated, raw: raw)
        }
        let total = Frame.headerSize + words * 4 + 4
        guard buffer.count >= total else { return nil }
        let raw = Array(buffer[0 ..< total])
        reset()
        do { return .frame(try Frame.decode(raw)) } catch let e as Frame.DecodeError { return .error(e, raw: raw) } catch { return nil }
    }
}

// MARK: - Little-endian byte helpers

public struct ByteWriter: Sendable {
    public private(set) var data: [UInt8] = []
    public init() {}
    public mutating func u8(_ v: UInt8) { data.append(v) }
    public mutating func u16(_ v: UInt16) { data.append(UInt8(v & 0xFF)); data.append(UInt8(v >> 8)) }
    public mutating func i16(_ v: Int16) { u16(UInt16(bitPattern: v)) }
    public mutating func u32(_ v: UInt32) { for s in stride(from: 0, to: 32, by: 8) { data.append(UInt8((v >> UInt32(s)) & 0xFF)) } }
    public mutating func i32(_ v: Int32) { u32(UInt32(bitPattern: v)) }
    public mutating func f32(_ v: Float) { u32(v.bitPattern) }
    public mutating func bytes(_ b: [UInt8]) { data.append(contentsOf: b) }
    public mutating func zeros(_ n: Int) { data.append(contentsOf: [UInt8](repeating: 0, count: n)) }
}

public struct ByteReader: Sendable {
    public enum ReadError: Error { case outOfRange }
    public let data: [UInt8]
    public private(set) var offset: Int
    public init(_ data: [UInt8], offset: Int = 0) { self.data = data; self.offset = offset }
    public var remaining: Int { data.count - offset }
    private mutating func take(_ n: Int) throws -> ArraySlice<UInt8> {
        guard offset + n <= data.count else { throw ReadError.outOfRange }
        defer { offset += n }
        return data[offset ..< offset + n]
    }
    public mutating func u8() throws -> UInt8 { try take(1).first! }
    public mutating func u16() throws -> UInt16 { let s = try take(2); return UInt16(s[s.startIndex]) | UInt16(s[s.startIndex + 1]) << 8 }
    public mutating func i16() throws -> Int16 { Int16(bitPattern: try u16()) }
    public mutating func u32() throws -> UInt32 {
        let s = try take(4); let i = s.startIndex
        return UInt32(s[i]) | UInt32(s[i + 1]) << 8 | UInt32(s[i + 2]) << 16 | UInt32(s[i + 3]) << 24
    }
    public mutating func i32() throws -> Int32 { Int32(bitPattern: try u32()) }
    public mutating func f32() throws -> Float { Float(bitPattern: try u32()) }
    public mutating func skip(_ n: Int) throws { _ = try take(n) }
    public mutating func bytes(_ n: Int) throws -> [UInt8] { Array(try take(n)) }
}

public extension Array where Element == UInt8 {
    var hex: String { map { String(format: "%02X", $0) }.joined() }
    var spacedHex: String { map { String(format: "%02X", $0) }.joined(separator: " ") }
    init?(hex: String) {
        let s = hex.filter { !$0.isWhitespace }
        guard s.count % 2 == 0 else { return nil }
        var out: [UInt8] = []; out.reserveCapacity(s.count / 2)
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2)
            guard let b = UInt8(s[i ..< j], radix: 16) else { return nil }
            out.append(b); i = j
        }
        self = out
    }
}
