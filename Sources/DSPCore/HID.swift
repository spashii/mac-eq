import Foundation
import IOKit.hid

/// Moves one report each way over the HID control pipe.
public protocol Transport: AnyObject {
    /// Called around every operation. Default: nothing.
    func begin() throws
    func end()
    /// SET_REPORT(Output), report ID in byte 0.
    func send(_ frame: [UInt8]) throws
    /// GET_REPORT(Input), report ID in byte 0.
    func receive() throws -> [UInt8]
}

public extension Transport {
    func begin() throws {}
    func end() {}
}

/// IOKit transport over SET_REPORT / GET_REPORT (not interrupt reads and writes).
public final class HIDTransport: Transport {
    public let device: IOHIDDevice
    let reportID: UInt8
    let length: Int

    public init(_ device: IOHIDDevice, reportID: UInt8, length: Int) {
        self.device = device
        self.reportID = reportID
        self.length = length
    }

    /// Opens the device exclusively for one operation, as hidapi does on macOS. No other
    /// program can interleave reports, and the device's own buttons go back to the system
    /// as soon as the operation ends.
    public func begin() throws {
        var r = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
        if r == kIOReturnExclusiveAccess { throw DSPError.busy }
        if r != kIOReturnSuccess { r = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone)) }
        try check(r, "open")
    }

    public func end() {
        IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    public func send(_ frame: [UInt8]) throws {
        var out = frame
        try check(IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(reportID), &out, out.count), "send")
    }

    public func receive() throws -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: length)
        buf[0] = reportID
        var len = CFIndex(length)
        try check(IOHIDDeviceGetReport(device, kIOHIDReportTypeInput, CFIndex(reportID), &buf, &len), "receive")
        return Array(buf.prefix(len))
    }

    private func check(_ r: IOReturn, _ what: String) throws {
        switch r {
        case kIOReturnSuccess: return
        case kIOReturnNoDevice, kIOReturnNotAttached, kIOReturnOffline, kIOReturnAborted, 0x1000_0003 /* MACH_SEND_INVALID_DEST */:
            throw DSPError.unplugged
        case kIOReturnNotPermitted, kIOReturnNotPrivileged: throw DSPError.accessDenied
        default: throw DSPError.noReply("\(what) 0x\(String(UInt32(bitPattern: r), radix: 16))")
        }
    }
}

public enum Access {
    @discardableResult public static func request() -> Bool { IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) }
}

public enum HIDDiscovery {
    static func matching(_ vid: Int, _ pid: Int) -> [String: Int] {
        [kIOHIDVendorIDKey: vid, kIOHIDProductIDKey: pid]
    }

    /// The device, found now.
    public static func device(vendorID: Int, productID: Int) throws -> IOHIDDevice {
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(m, matching(vendorID, productID) as CFDictionary)
        // Trust the outcome, not IOHIDCheckAccess, which can say "denied" for a process the
        // system still lets open the device.
        let r = IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone))
        guard let set = IOHIDManagerCopyDevices(m) as? Set<IOHIDDevice>, let dev = set.first else {
            throw r == kIOReturnNotPermitted ? DSPError.accessDenied : DSPError.notConnected
        }
        return dev
    }

    /// Whether the device is on the bus. Cheap enough to poll.
    public static func isPresent(vendorID: Int, productID: Int) -> Bool {
        var it: io_iterator_t = 0
        let match = IOServiceMatching(kIOHIDDeviceKey) as NSMutableDictionary
        match[kIOHIDVendorIDKey] = vendorID
        match[kIOHIDProductIDKey] = productID
        guard IOServiceGetMatchingServices(kIOMainPortDefault, match, &it) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(it) }
        let s = IOIteratorNext(it)
        guard s != 0 else { return false }
        IOObjectRelease(s)
        return true
    }

    /// Calls `onChange` on the main run loop whenever a matching device arrives or leaves.
    public final class Watcher {
        private let manager: IOHIDManager
        public var onChange: (() -> Void)?

        public init(_ devices: [(vendorID: Int, productID: Int)]) {
            manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
            IOHIDManagerSetDeviceMatchingMultiple(manager, devices.map { matching($0.vendorID, $0.productID) } as CFArray)
        }

        public func start() {
            let ctx = Unmanaged.passUnretained(self).toOpaque()
            IOHIDManagerRegisterDeviceMatchingCallback(manager, { ctx, _, _, _ in
                Unmanaged<Watcher>.fromOpaque(ctx!).takeUnretainedValue().onChange?()
            }, ctx)
            IOHIDManagerRegisterDeviceRemovalCallback(manager, { ctx, _, _, _ in
                Unmanaged<Watcher>.fromOpaque(ctx!).takeUnretainedValue().onChange?()
            }, ctx)
            IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }
    }
}

/// Advisory cross-process lock, so two mac-eq processes never talk to a device at
/// once (the exclusive open in `HIDTransport` covers other apps).
public final class DeviceLock {
    private let path: String
    private var fd: Int32 = -1

    public init(name: String) { path = NSTemporaryDirectory() + "mac-eq-\(name)-\(getuid()).lock" }

    public func acquire(timeout: TimeInterval = 15) throws {
        fd = open(path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return } // can't lock: carry on rather than refuse to work
        let end = Date().addingTimeInterval(timeout)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            if Date() > end { close(fd); fd = -1; throw DSPError.busy }
            usleep(50_000)
        }
    }

    public func release() {
        guard fd >= 0 else { return }
        flock(fd, LOCK_UN)
        close(fd)
        fd = -1
    }
}
