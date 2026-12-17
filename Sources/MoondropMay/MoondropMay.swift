import Foundation
import DSPCore

/// Plugin for the Moondrop MAY (USB 35D8:1497).
public enum MoondropMayPlugin: DevicePlugin {
    public static let info = DeviceInfo(
        id: "moondrop-may",
        name: "Moondrop MAY",
        vendorID: 0x35D8,
        productID: 0x1497,
        // Gain ceiling is FreeDSP Studio's conservative one.
        limits: Limits(bands: 9, freq: 20...20000, gain: -12...3, q: 0.2...10)
    )

    public static func open() -> DSPDevice {
        MoondropMay(
            connect: { HIDTransport(try HIDDiscovery.device(vendorID: info.vendorID, productID: info.productID),
                                    reportID: Gen1.reportID, length: Gen1.frameLength) },
            isPresent: { HIDDiscovery.isPresent(vendorID: info.vendorID, productID: info.productID) },
            audio: AudioRoute(vendorID: info.vendorID, productID: info.productID))
    }
}

/// The MAY's driver.
///
/// Every operation finds the cable afresh, because the MAY restarts itself (drops off USB
/// for ~0.2 s) about half a second after it saves an EQ to flash. A write therefore sends
/// every frame and checks its echo, waits out the restart, waits for the audio interface
/// too (it comes back after the control interface; talking to the cable before then can
/// leave audio dead), puts the default output back, and only then reads the bank back from
/// flash. That last read is what proves the EQ was saved.
public final class MoondropMay: DSPDevice {
    public let info = MoondropMayPlugin.info
    public var trace: ((String, [UInt8]) -> Void)?

    let connect: () throws -> Transport
    /// Whether the cable is on the bus right now. nil: don't wait for a restart (tests).
    let isPresent: (() -> Bool)?
    let lock: DeviceLock?
    /// The cable's audio output. nil: don't manage audio (tests).
    let audio: AudioRoute?

    // Pacing as in FreeDSP Studio, which is tested on hardware.
    static let readSettle: useconds_t = 12_000
    static let writeGap: useconds_t = 6_000
    static let attempts = 4
    static let restartStart: TimeInterval = 2.5 // the drop begins ~0.6 s after commit
    static let restartEnd: TimeInterval = 8
    static let afterRestart: useconds_t = 300_000
    static let audioTimeout: TimeInterval = 6
    static let afterAudio: useconds_t = 600_000
    static let parkSettle: useconds_t = 300_000

    public init(connect: @escaping () throws -> Transport, isPresent: (() -> Bool)?, audio: AudioRoute? = nil,
                lock: DeviceLock? = DeviceLock(name: MoondropMayPlugin.info.id)) {
        self.connect = connect
        self.isPresent = isPresent
        self.audio = audio
        self.lock = lock
    }

    public func state() throws -> DeviceState {
        try locked { try session(read) }
    }

    public func write(_ bands: [Band], preamp: Double, phase: ((WritePhase) -> Void)?) throws -> DeviceState {
        try info.limits.check(bands)
        guard (-30.0...0.0).contains(preamp) else { throw DSPError.invalidEQ("preamp \(preamp) dB out of range") }
        return try locked {
            let frames = Gen1.writeSequence(bands, preamp: preamp)
            let route = audio?.snapshot()
            let parked = route.flatMap { audio?.park($0) }
            if parked != nil { usleep(Self.parkSettle) }
            do {
                try session { t in
                    for (i, f) in frames.enumerated() {
                        guard try exchange(t, f) else { throw DSPError.writeIncomplete(sent: frames.count, acked: i) }
                        usleep(Self.writeGap)
                        phase?(.sending(Double(i + 1) / Double(frames.count)))
                    }
                }
                phase?(.restarting)
                try awaitRestart()
                if let audio, route?.uid != nil {
                    _ = audio.waitForOutput(timeout: Self.audioTimeout)
                    usleep(Self.afterAudio)
                }
            } catch {
                if let parked { audio?.unpark(parked) }
                throw error
            }
            if let parked { audio?.unpark(parked) } else if let route { audio?.restore(route) }
            phase?(.verifying)
            let state = try session(read)
            let want = bands.map(Gen1.stored)
            let wrong = zip(state.bank, want).enumerated().filter { $0.element.0 != $0.element.1 }.map { $0.offset + 1 }
            guard state.isCustom, wrong.isEmpty else { throw DSPError.verifyFailed(bands: wrong.isEmpty ? [0] : wrong) }
            return state
        }
    }

    // MARK: internals

    private func locked<T>(_ body: () throws -> T) throws -> T {
        if let lock { try lock.acquire() }
        defer { lock?.release() }
        return try body()
    }

    private func session<T>(_ body: (Transport) throws -> T) throws -> T {
        let t = try connect()
        try t.begin()
        defer { t.end() }
        return try body(t)
    }

    /// Waits for the post-save restart: gone, then back. If the cable never drops (other
    /// firmware), carries on after the window; if it drops and doesn't return, that's an error.
    private func awaitRestart() throws {
        guard let isPresent else { return }
        let start = Date()
        while isPresent() {
            if Date().timeIntervalSince(start) > Self.restartStart { return }
            usleep(20_000)
        }
        while !isPresent() {
            if Date().timeIntervalSince(start) > Self.restartEnd { throw DSPError.unplugged }
            usleep(20_000)
        }
        usleep(Self.afterRestart)
    }

    private func read(_ t: Transport) throws -> DeviceState {
        let slot = try query(t, Gen1.readSlotRequest, settle: 10_000, what: "slot", parse: Gen1.parseSlot)
        let bank = try (1...info.limits.bands).map { n in
            try query(t, Gen1.readBandRequest(n), settle: Self.readSettle, what: "band \(n)") { Gen1.parseBand($0, n: n) }
        }
        return DeviceState(slot: slot.description, isCustom: slot == .custom, bank: bank) { $0.map(Gen1.stored) }
    }

    /// Sends a set-frame until the cable echoes it back exactly. Every set-frame is
    /// idempotent, so a resend can't change the result.
    private func exchange(_ t: Transport, _ f: [UInt8]) throws -> Bool {
        for _ in 0..<Self.attempts {
            trace?(">", f)
            try t.send(f)
            if let d = try? t.receive() {
                trace?("<", d)
                if Gen1.acknowledges(d, f) { return true }
            }
            usleep(20_000)
        }
        return false
    }

    private func query<T>(_ t: Transport, _ f: [UInt8], settle: useconds_t, what: String, parse: ([UInt8]) -> T?) throws -> T {
        for _ in 0..<Self.attempts {
            trace?(">", f)
            try t.send(f)
            usleep(settle)
            if let d = try? t.receive() {
                trace?("<", d)
                if let v = parse(d) { return v }
            }
            usleep(20_000)
        }
        throw DSPError.noReply(what)
    }
}

