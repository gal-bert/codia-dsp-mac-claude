import Foundation

// The Windows app saves tunes with .NET's BinaryFormatter (MS-NRBF). This reads and writes just the parts of that
// format those files use. It only ever produces plain values: no type named in a file is looked up or created, and
// every count is checked against the data, so a damaged or hostile file can only fail to load.

public enum NrbfError: Error, Equatable { case malformed(String) }

/// A parsed file: numbered objects that point at each other by id.
struct NrbfDocument {
    enum Item: Equatable { case null, int(Int64), float(Double), ref(Int32) }
    enum Node: Equatable {
        case string(String)
        case object(type: String, fields: [String: Item])
        case array(lengths: [Int], items: [Item])
    }
    private(set) var root: Int32 = 0
    private(set) var nodes: [Int32: Node] = [:]

    private static let maxItems = 65_536, maxDepth = 32

    private enum MemberType { case primitive(UInt8), other }
    private struct ClassLayout { var type: String; var names: [String]; var types: [MemberType] }
    private enum Record { case item(Item), nulls(Int), library, end }

    init(_ data: [UInt8]) throws {
        var r = ByteReader(data)
        do {
            guard try r.u8() == 0 else { throw NrbfError.malformed("no header") }
            root = try r.i32()
            _ = try r.i32()
            guard try r.i32() == 1, try r.i32() == 0 else { throw NrbfError.malformed("unknown version") }
            var layouts: [Int32: ClassLayout] = [:]
            while true { if case .end = try record(&r, &layouts, depth: 0) { break } }
        } catch is ByteReader.ReadError { throw NrbfError.malformed("the file ends too early") }
    }

    private mutating func add(_ id: Int32, _ n: Node) throws {
        guard nodes.count < Self.maxItems else { throw NrbfError.malformed("too many objects") }
        guard nodes.updateValue(n, forKey: id) == nil else { throw NrbfError.malformed("object \(id) appears twice") }
    }

    private static func string(_ r: inout ByteReader) throws -> String {
        var n = 0, shift = 0
        while true {
            let b = try r.u8()
            n |= Int(b & 0x7F) << shift
            if b & 0x80 == 0 { break }
            shift += 7
            guard shift < 35 else { throw NrbfError.malformed("bad text length") }
        }
        return String(decoding: try r.bytes(n), as: UTF8.self)
    }

    private static func primitive(_ code: UInt8, _ r: inout ByteReader) throws -> Item {
        switch code {
        case 1, 2: return .int(Int64(try r.u8()))
        case 6: let lo = UInt64(try r.u32()), hi = UInt64(try r.u32()); return .float(Double(bitPattern: hi << 32 | lo))
        case 7: return .int(Int64(try r.i16()))
        case 8: return .int(Int64(try r.i32()))
        case 9, 16: let lo = UInt64(try r.u32()), hi = UInt64(try r.u32()); return .int(Int64(bitPattern: hi << 32 | lo))
        case 10: return .int(Int64(Int8(bitPattern: try r.u8())))
        case 11: return .float(Double(try r.f32()))
        case 14: return .int(Int64(try r.u16()))
        case 15: return .int(Int64(try r.u32()))
        default: throw NrbfError.malformed("value type \(code)")
        }
    }

    private static func memberType(_ kind: UInt8, _ r: inout ByteReader) throws -> MemberType {
        switch kind {
        case 0: return .primitive(try r.u8())
        case 1, 2, 5, 6: return .other
        case 3: _ = try string(&r); return .other
        case 4: _ = try string(&r); _ = try r.i32(); return .other
        case 7: _ = try r.u8(); return .other
        default: throw NrbfError.malformed("member type \(kind)")
        }
    }

    private static func count(_ n: Int32) throws -> Int {
        guard n >= 0, n <= maxItems else { throw NrbfError.malformed("list length \(n)") }
        return Int(n)
    }

    /// `DevModule+<Index>k__BackingField` → `Index`.
    static func shortName(_ s: String) -> String {
        var t = s.split(separator: "+").last.map(String.init) ?? s
        if t.hasPrefix("<"), let e = t.firstIndex(of: ">") { t = String(t[t.index(after: t.startIndex) ..< e]) }
        return t
    }

    /// The next record that carries a value (library declarations are skipped).
    private mutating func value(_ r: inout ByteReader, _ l: inout [Int32: ClassLayout], depth: Int) throws -> Record {
        while true {
            let v = try record(&r, &l, depth: depth)
            if case .library = v { continue }
            if case .end = v { throw NrbfError.malformed("the data stops inside an object") }
            return v
        }
    }

    private mutating func object(_ id: Int32, _ c: ClassLayout, _ r: inout ByteReader, _ l: inout [Int32: ClassLayout], depth: Int) throws -> Record {
        var f: [String: Item] = [:]
        for (name, type) in zip(c.names, c.types) {
            switch type {
            case .primitive(let code): f[name] = try Self.primitive(code, &r)
            case .other:
                guard case .item(let i) = try value(&r, &l, depth: depth + 1) else { throw NrbfError.malformed("field \(name)") }
                f[name] = i
            }
        }
        try add(id, .object(type: c.type, fields: f))
        return .item(.ref(id))
    }

    private mutating func items(_ n: Int, _ type: MemberType, _ r: inout ByteReader, _ l: inout [Int32: ClassLayout], depth: Int) throws -> [Item] {
        var out: [Item] = []
        while out.count < n {
            if case .primitive(let code) = type { out.append(try Self.primitive(code, &r)); continue }
            switch try value(&r, &l, depth: depth + 1) {
            case .item(let i): out.append(i)
            case .nulls(let k):
                guard k > 0, k <= n - out.count else { throw NrbfError.malformed("too many empty items") }
                out.append(contentsOf: repeatElement(.null, count: k))
            case .library, .end: throw NrbfError.malformed("list item")
            }
        }
        return out
    }

    private mutating func record(_ r: inout ByteReader, _ l: inout [Int32: ClassLayout], depth: Int) throws -> Record {
        guard depth < Self.maxDepth else { throw NrbfError.malformed("nested too deeply") }
        let kind = try r.u8()
        switch kind {
        case 1:
            let id = try r.i32(), meta = try r.i32()
            guard let c = l[meta] else { throw NrbfError.malformed("unknown layout \(meta)") }
            l[id] = c
            return try object(id, c, &r, &l, depth: depth)
        case 4, 5:
            let id = try r.i32(), type = try Self.string(&r), n = try Self.count(try r.i32())
            var names: [String] = []
            for _ in 0 ..< n { names.append(Self.shortName(try Self.string(&r))) }
            let kinds = try r.bytes(n)
            var types: [MemberType] = []
            for k in kinds { types.append(try Self.memberType(k, &r)) }
            if kind == 5 { _ = try r.i32() }
            let c = ClassLayout(type: type, names: names, types: types)
            l[id] = c
            return try object(id, c, &r, &l, depth: depth)
        case 6:
            let id = try r.i32()
            try add(id, .string(try Self.string(&r)))
            return .item(.ref(id))
        case 7:
            let id = try r.i32(), shape = try r.u8(), rank = try r.i32()
            guard shape <= 2, (1 ... 4).contains(rank) else { throw NrbfError.malformed("list shape") }
            var lengths: [Int] = [], total = 1
            for _ in 0 ..< rank {
                let n = try Self.count(try r.i32())
                lengths.append(n); total *= n
                guard total <= Self.maxItems else { throw NrbfError.malformed("list too long") }
            }
            let type = try Self.memberType(try r.u8(), &r)
            try add(id, .array(lengths: lengths, items: try items(total, type, &r, &l, depth: depth)))
            return .item(.ref(id))
        case 9: return .item(.ref(try r.i32()))
        case 10: return .item(.null)
        case 11: return .end
        case 12: _ = try r.i32(); _ = try Self.string(&r); return .library
        case 13: return .nulls(Int(try r.u8()))
        case 14: return .nulls(try Self.count(try r.i32()))
        case 15, 16, 17:
            let id = try r.i32(), n = try Self.count(try r.i32())
            let type: MemberType = kind == 15 ? .primitive(try r.u8()) : .other
            try add(id, .array(lengths: [n], items: try items(n, type, &r, &l, depth: depth)))
            return .item(.ref(id))
        default: throw NrbfError.malformed("record \(kind)")
        }
    }
}

/// Writes an object graph the way BinaryFormatter does: breadth first, ids in the order objects are met,
/// each class described once.
struct NrbfWriter {
    indirect enum Value {
        case null
        case u8(UInt8), i16(Int16), u16(UInt16), i32(Int32), u32(UInt32), f32(Float)
        case text(String)
        /// Field values in the class's own order.
        case object(String, [Value])
        case objects(String, lengths: [Int], [Value])
        case texts([String])
        case u16s([UInt16])
    }
    enum MemberType {
        case primitive(UInt8), text, texts, primitives(UInt8), type(String)
    }

    let library: String
    let layouts: [String: [(name: String, type: MemberType)]]
    private var w = ByteWriter()
    private var nextId: Int32 = 1
    private var queue: [(id: Int32, value: Value)] = []
    private var classIds: [String: Int32] = [:]
    private var textIds: [String: Int32] = [:]
    private var libraryId: Int32 = 0

    static func encode(_ root: Value, library: String, layouts: [String: [(name: String, type: MemberType)]]) -> [UInt8] {
        var s = NrbfWriter(library: library, layouts: layouts)
        return s.run(root)
    }
    private init(library: String, layouts: [String: [(name: String, type: MemberType)]]) { self.library = library; self.layouts = layouts }

    private mutating func newId() -> Int32 { defer { nextId += 1 }; return nextId }
    private mutating func i32(_ v: Int32) { w.u32(UInt32(bitPattern: v)) }
    private mutating func text(_ s: String) {
        let b = Array(s.utf8)
        var n = b.count
        while n >= 0x80 { w.u8(UInt8(n & 0x7F) | 0x80); n >>= 7 }
        w.u8(UInt8(n)); w.bytes(b)
    }

    private mutating func run(_ root: Value) -> [UInt8] {
        w.u8(0)
        let id = newId()
        i32(id); i32(-1); i32(1); i32(0)
        libraryId = newId()
        w.u8(12); i32(libraryId); text(library)
        queue = [(id, root)]
        var i = 0
        while i < queue.count { write(queue[i].id, queue[i].value); i += 1 }
        w.u8(11)
        return w.data
    }

    private mutating func type(_ t: MemberType) {
        switch t {
        case .primitive(let c), .primitives(let c): w.u8(c)
        case .type(let n): text(n); i32(libraryId)
        case .text, .texts: break
        }
    }
    private func kind(_ t: MemberType) -> UInt8 {
        switch t { case .primitive: return 0; case .text: return 1; case .type: return 4; case .texts: return 6; case .primitives: return 7 }
    }

    /// Writes a value in place: numbers directly, everything else as a reference to be written later.
    private mutating func inline(_ v: Value) {
        switch v {
        case .null: w.u8(10)
        case .u8(let x): w.u8(x)
        case .i16(let x): w.i16(x)
        case .u16(let x): w.u16(x)
        case .i32(let x): i32(x)
        case .u32(let x): w.u32(x)
        case .f32(let x): w.f32(x)
        case .text(let s):
            if let id = textIds[s] { w.u8(9); i32(id) } else {
                let id = newId()
                textIds[s] = id
                w.u8(6); i32(id); text(s)
            }
        case .object, .objects, .texts, .u16s:
            let id = newId()
            queue.append((id, v))
            w.u8(9); i32(id)
        }
    }

    private mutating func write(_ id: Int32, _ v: Value) {
        switch v {
        case .object(let name, let fields):
            let layout = layouts[name] ?? []
            precondition(layout.count == fields.count, "\(name) needs \(layout.count) fields")
            if let meta = classIds[name] { w.u8(1); i32(id); i32(meta) } else {
                classIds[name] = id
                w.u8(5); i32(id); text(name); i32(Int32(layout.count))
                for m in layout { text(m.name) }
                for m in layout { w.u8(kind(m.type)) }
                for m in layout { type(m.type) }
                i32(libraryId)
            }
            for f in fields { inline(f) }
        case .objects(let element, let lengths, let items):
            w.u8(7); i32(id); w.u8(lengths.count > 1 ? 2 : 0); i32(Int32(lengths.count))
            for n in lengths { i32(Int32(n)) }
            w.u8(4); type(.type(element))
            for x in items { inline(x) }      // empty places are written one by one, as .NET does for two-dimensional lists
        case .texts(let a):
            w.u8(17); i32(id); i32(Int32(a.count))
            for s in a { inline(.text(s)) }
            _ = newId()                       // .NET uses up one number here; skipping it keeps files byte-identical
        case .u16s(let a):
            w.u8(15); i32(id); i32(Int32(a.count)); w.u8(14)
            for x in a { w.u16(x) }
        default: preconditionFailure("numbers are written in place")
        }
    }
}
