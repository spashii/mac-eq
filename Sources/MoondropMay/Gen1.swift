import Foundation
import DSPCore

/// Moondrop gen-1 wire protocol (MAY, DUSK-SP, FreeDSP), ported from FreeDSP Studio
/// (MIT, EffectiveEquivalent) tools/app/src/dsp.rs. Pure: builds and parses 62-byte frames.
///
/// Frame: [report 0x01, 0, len, 0, cmd, flag, 0, 0x23, 0x2d, 0xb3, dword0, dword1, …] little-endian.
/// flag 0x00 = set, 0x01 = get. A reply echoes cmd and sets bit 7 of flag.
public enum Gen1 {
    public static let reportID: UInt8 = 0x01
    public static let frameLength = 62

    static let cmdSlot: UInt8 = 0x5a
    static let cmdSet: UInt8 = 0xdc
    static let cmdGetBand: UInt8 = 0xdd

    public static func frame(_ cmd: UInt8, _ flag: UInt8, _ dwords: [Int32]) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: frameLength)
        let head: [UInt8] = [reportID, 0, 0x0d, 0, cmd, flag, 0, 0x23, 0x2d, 0xb3]
        b.replaceSubrange(0..<head.count, with: head)
        for (i, d) in dwords.enumerated() {
            let u = UInt32(bitPattern: d)
            for j in 0..<4 { b[10 + i * 4 + j] = UInt8((u >> (8 * j)) & 0xff) }
        }
        return b
    }

    static func dword(_ d: [UInt8], _ o: Int) -> Int32 {
        Int32(bitPattern: UInt32(d[o]) | UInt32(d[o + 1]) << 8 | UInt32(d[o + 2]) << 16 | UInt32(d[o + 3]) << 24)
    }

    // MARK: requests

    public static let readSlotRequest = frame(cmdSlot, 0x01, [0x5a])
    public static func selectSlot(_ slot: Int32) -> [UInt8] { frame(cmdSlot, 0x00, [0x5a, slot]) }
    public static func readBandRequest(_ n: Int) -> [UInt8] { frame(cmdGetBand, 0x01, [Int32(n)]) }
    public static let commit = frame(cmdSet, 0x00, [0xff])

    static func gain24(_ g: Double) -> Int32 {
        let r = Int32(g.rounded())
        return r < 0 ? 0x1000000 + r : r
    }

    /// The band's freq/Q/gain/type record, which is what the cable reports on read-back.
    public static func bandRecord(_ index: Int, _ b: Band) -> [UInt8] {
        frame(cmdSet, 0x00, [0, Int32(index + 1), Int32(b.freq.rounded()), Int32((b.q * 256).rounded()), b.type.rawValue, gain24(b.gain)])
    }

    public static func coefficientFrame(_ index: Int, rate: Int32, _ c: [Int32]) -> [UInt8] {
        frame(cmdSet, 0x00, [rate, Int32(index + 1), 3] + c)
    }

    /// The full write sequence: select custom slot, 9 records, 9×5 coefficient sets, commit.
    /// The cable has no preamp register: the preamp is a flat gain folded into the numerator
    /// of the last band that has gain, which moves the whole cascaded curve down intact.
    public static func writeSequence(_ bands: [Band], preamp: Double) -> [[UInt8]] {
        let k = pow(10, preamp / 20)
        let carrier = k == 1 ? -1 : (bands.lastIndex { $0.gain != 0 } ?? bands.count - 1)
        var frames = [selectSlot(0)]
        for (i, b) in bands.enumerated() { frames.append(bandRecord(i, b)) }
        for (i, b) in bands.enumerated() {
            for r in DSP.rates {
                var c = DSP.coefficients(b, fs: r.hz)
                if i == carrier { for j in 0..<3 { c[j] = Int32((Double(c[j]) * k).rounded()) } }
                frames.append(coefficientFrame(i, rate: r.code, c))
            }
        }
        frames.append(commit)
        return frames
    }

    // MARK: replies

    static func isReply(_ d: [UInt8], to cmd: UInt8) -> Bool {
        d.count >= 10 && d[0] == reportID && d[4] == cmd && d[5] & 0x80 != 0
    }

    /// A band as the cable stores its record: whole Hz, whole dB, Q in 1/256 steps.
    /// Read-back returns exactly this, so it is what writes are verified against.
    public static func stored(_ b: Band) -> Band {
        Band(b.type, b.freq.rounded(), b.gain.rounded(), (b.q * 256).rounded() / 256)
    }

    public static func parseSlot(_ d: [UInt8]) -> Slot? {
        guard isReply(d, to: cmdSlot), d.count >= 18, d[10] == 0x5a else { return nil }
        return Slot(dword(d, 14))
    }

    /// A band reply, only if it answers band `n` (the reply echoes the band number at byte 14).
    public static func parseBand(_ d: [UInt8], n: Int) -> Band? {
        guard isReply(d, to: cmdGetBand), d.count >= 34, dword(d, 14) == Int32(n) else { return nil }
        var g = Int32(d[30]) | Int32(d[31]) << 8 | Int32(d[32]) << 16
        if g & 0x800000 != 0 { g -= 0x1000000 }
        guard let type = FilterType(rawValue: dword(d, 26)) else { return nil }
        return Band(type, Double(dword(d, 18)), Double(g), Double(dword(d, 22)) / 256)
    }

    /// True if `d` acknowledges the set-frame `sent`. The MAY echoes the whole payload back
    /// (checked on hardware for every frame of a write), so this proves the cable received
    /// exactly these coefficients — the part read-back can't show.
    public static func acknowledges(_ d: [UInt8], _ sent: [UInt8]) -> Bool {
        isReply(d, to: sent[4]) && d.count == sent.count && d[10...] == sent[10...]
    }
}

/// The cable's active slot: 0 is the writable custom bank, 1-5 are the MAY's firmware tunings.
public enum Slot: Equatable, Sendable, CustomStringConvertible {
    case custom
    case firmware(Int32)

    public init(_ raw: Int32) { self = raw == 0 ? .custom : .firmware(raw) }

    public static let firmwareNames: [Int32: String] = [1: "Standard", 2: "Bass Head", 3: "Reference", 4: "No Bass", 5: "Harman Style"]

    public var description: String {
        switch self {
        case .custom: "Custom EQ"
        case .firmware(let n): Self.firmwareNames[n] ?? "Firmware \(n)"
        }
    }
}
