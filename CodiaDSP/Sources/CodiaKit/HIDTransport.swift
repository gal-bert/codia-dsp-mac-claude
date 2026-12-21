import Foundation
import IOKit
import IOKit.hid

/// What IOKit reports about a matching HID interface. Used by `codia-probe list` and the app's device picker.
public struct HIDDeviceDescription: Sendable, CustomStringConvertible {
    public var vendorID: Int, productID: Int
    public var product: String, manufacturer: String, serial: String
    public var usagePage: Int, usage: Int
    public var maxInputReportSize: Int, maxOutputReportSize: Int, maxFeatureReportSize: Int
    public var locationID: Int
    public var transport: String

    public var description: String {
        String(format: "VID %04X PID %04X  \"%@\" by \"%@\"  usage %04X:%04X  in/out/feature report %d/%d/%d bytes  location 0x%08X  %@",
               vendorID, productID, product, manufacturer, usagePage, usage,
               maxInputReportSize, maxOutputReportSize, maxFeatureReportSize, locationID, transport)
    }
}

public final class HIDTransport: ReportTransport, @unchecked Sendable {
    public static let vendorID = 0x28E9   // GigaDevice
    public static let productID = 0x028A  // Codia DSP (UsbDataSend.USB_PRODUCT_ID)

    public let reportSize: Int
    public let info: HIDDeviceDescription
    public var description: String { "USB HID \(info.product.isEmpty ? "device" : info.product) (\(String(format: "%04X:%04X", info.vendorID, info.productID)))" }

    private let manager: IOHIDManager
    private let device: IOHIDDevice
    private let inputBuffer: UnsafeMutablePointer<UInt8>
    private let inputBufferSize: Int
    private var runLoop: CFRunLoop?
    private var thread: Thread?
    private let lock = NSLock()
    private var inputHandler: (@Sendable ([UInt8]) -> Void)?
    private var removalHandler: (@Sendable () -> Void)?
    private var closed = false

    // MARK: Enumeration

    private static func prop(_ d: IOHIDDevice, _ key: String) -> Any? { IOHIDDeviceGetProperty(d, key as CFString) }
    private static func int(_ d: IOHIDDevice, _ key: String) -> Int { (prop(d, key) as? NSNumber)?.intValue ?? 0 }
    private static func str(_ d: IOHIDDevice, _ key: String) -> String { (prop(d, key) as? String) ?? "" }

    static func describe(_ d: IOHIDDevice) -> HIDDeviceDescription {
        HIDDeviceDescription(vendorID: int(d, kIOHIDVendorIDKey), productID: int(d, kIOHIDProductIDKey),
                             product: str(d, kIOHIDProductKey), manufacturer: str(d, kIOHIDManufacturerKey), serial: str(d, kIOHIDSerialNumberKey),
                             usagePage: int(d, kIOHIDPrimaryUsagePageKey), usage: int(d, kIOHIDPrimaryUsageKey),
                             maxInputReportSize: int(d, kIOHIDMaxInputReportSizeKey), maxOutputReportSize: int(d, kIOHIDMaxOutputReportSizeKey),
                             maxFeatureReportSize: int(d, kIOHIDMaxFeatureReportSizeKey), locationID: int(d, kIOHIDLocationIDKey),
                             transport: str(d, kIOHIDTransportKey))
    }

    private static func matchingDevices(vendorID: Int, productID: Int?) -> (IOHIDManager, [IOHIDDevice]) {
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        var match: [String: Any] = [kIOHIDVendorIDKey: vendorID]
        if let productID { match[kIOHIDProductIDKey] = productID }
        IOHIDManagerSetDeviceMatching(m, match as CFDictionary)
        let set = IOHIDManagerCopyDevices(m) as? Set<IOHIDDevice> ?? []
        return (m, Array(set))
    }

    /// Lists every HID interface with the given vendor ID (default: GigaDevice 0x28E9). Read-only.
    public static func list(vendorID: Int = HIDTransport.vendorID, productID: Int? = nil) -> [HIDDeviceDescription] {
        matchingDevices(vendorID: vendorID, productID: productID).1.map(describe).sorted { $0.locationID < $1.locationID }
    }

    // MARK: Open

    public enum OpenError: Error, LocalizedError {
        case notFound, noUsableInterface, openFailed(IOReturn)
        public var errorDescription: String? {
            switch self {
            case .notFound: return "No Codia DSP (USB 28E9:028A) is connected."
            case .noUsableInterface: return "The DSP was found but none of its HID interfaces has input and output reports."
            case .openFailed(let r): return String(format: "Could not open the DSP's HID interface (IOReturn 0x%08X).", r)
            }
        }
    }

    /// Opens the first interface that has both input and output reports (the Windows app matches VID/PID only).
    public static func open(vendorID: Int = HIDTransport.vendorID, productID: Int = HIDTransport.productID) throws -> HIDTransport {
        let (m, devs) = matchingDevices(vendorID: vendorID, productID: productID)
        guard !devs.isEmpty else { throw OpenError.notFound }
        let usable = devs.filter { int($0, kIOHIDMaxInputReportSizeKey) > 0 && int($0, kIOHIDMaxOutputReportSizeKey) > 0 }
            .sorted { int($0, kIOHIDPrimaryUsagePageKey) > int($1, kIOHIDPrimaryUsagePageKey) }   // vendor pages (0xFF00+) first
        guard let d = usable.first else { throw OpenError.noUsableInterface }
        let r = IOHIDDeviceOpen(d, IOOptionBits(kIOHIDOptionsTypeNone))
        guard r == kIOReturnSuccess else { throw OpenError.openFailed(r) }
        return HIDTransport(manager: m, device: d)
    }

    private init(manager: IOHIDManager, device: IOHIDDevice) {
        self.manager = manager
        self.device = device
        self.info = HIDTransport.describe(device)
        self.reportSize = max(1, info.maxOutputReportSize)
        self.inputBufferSize = max(64, info.maxInputReportSize)
        self.inputBuffer = .allocate(capacity: inputBufferSize)

        // Dedicated run-loop thread so callbacks work the same in the CLI and in the app.
        let ready = DispatchSemaphore(value: 0)
        let t = Thread { [unowned self] in
            self.runLoop = CFRunLoopGetCurrent()
            let ctx = Unmanaged.passUnretained(self).toOpaque()
            IOHIDDeviceRegisterInputReportCallback(self.device, self.inputBuffer, self.inputBufferSize, { ctx, result, _, _, reportID, report, length in
                guard let ctx, result == kIOReturnSuccess else { return }
                let me = Unmanaged<HIDTransport>.fromOpaque(ctx).takeUnretainedValue()
                var bytes = Array(UnsafeBufferPointer(start: report, count: length))
                // Devices with report IDs deliver the ID as byte 0; the protocol frames never start with one.
                if reportID != 0, bytes.first == UInt8(truncatingIfNeeded: reportID) { bytes.removeFirst() }
                me.lock.lock(); let h = me.inputHandler; me.lock.unlock()
                h?(bytes)
            }, ctx)
            IOHIDDeviceRegisterRemovalCallback(self.device, { ctx, _, _ in
                guard let ctx else { return }
                let me = Unmanaged<HIDTransport>.fromOpaque(ctx).takeUnretainedValue()
                me.lock.lock(); let h = me.removalHandler; me.lock.unlock()
                h?()
            }, ctx)
            IOHIDDeviceScheduleWithRunLoop(self.device, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
            ready.signal()
            while !self.isClosed { CFRunLoopRunInMode(.defaultMode, 0.25, false) }
        }
        t.name = "CodiaDSP.HID"
        t.qualityOfService = .userInitiated
        thread = t
        t.start()
        ready.wait()
    }

    private var isClosed: Bool { lock.lock(); defer { lock.unlock() }; return closed }

    public func setInputHandler(_ handler: @escaping @Sendable ([UInt8]) -> Void) { lock.lock(); inputHandler = handler; lock.unlock() }
    public func setRemovalHandler(_ handler: @escaping @Sendable () -> Void) { lock.lock(); removalHandler = handler; lock.unlock() }

    public func send(report: [UInt8]) throws {
        precondition(report.count == reportSize)
        guard !isClosed else { throw OpenError.notFound }
        let r = report.withUnsafeBufferPointer { IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, $0.baseAddress!, $0.count) }
        guard r == kIOReturnSuccess else { throw CodiaError.transport(String(format: "IOHIDDeviceSetReport failed: 0x%08X", r)) }
    }

    public func close() {
        lock.lock()
        if closed { lock.unlock(); return }
        closed = true
        inputHandler = nil
        lock.unlock()
        if let rl = runLoop { IOHIDDeviceUnscheduleFromRunLoop(device, rl, CFRunLoopMode.defaultMode.rawValue); CFRunLoopWakeUp(rl) }
        IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    deinit {
        close()
        inputBuffer.deallocate()
    }
}
