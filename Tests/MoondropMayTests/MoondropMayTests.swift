import XCTest
import DSPCore
@testable import MoondropMay

final class ProtocolTests: XCTestCase {
    /// Byte-for-byte against a direct port of FreeDSP Studio's write_bank, schranz at −8 dB:
    /// the exact frames the MAY took when this EQ was first written and listened to.
    func testWriteSequenceGolden() throws {
        let url = Bundle.module.url(forResource: "schranz-frames", withExtension: "txt", subdirectory: "Resources")!
        let want = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").dropFirst().map(String.init)
        let got = Gen1.writeSequence(Library.preset("schranz")!.bands, preamp: -8)
            .map { $0.map { String(format: "%02x", $0) }.joined() }
        XCTAssertEqual(got.count, 56)
        XCTAssertEqual(got, want)
    }

    func testNoPreampLeavesCoefficientsUntouched() {
        let flat = Library.preset("flat")!.bands
        let seq = Gen1.writeSequence(flat, preamp: 0)
        // A flat peak at 0 dB is a pass-through: b0 = 1, b1 = a1, b2 = a2 (scaled 2^22).
        let c = seq[10] // first coefficient frame
        XCTAssertEqual(Gen1.dword(c, 22), 4_194_304)
    }

    func testBandReplyMustEchoBandNumber() {
        // Captured from the MAY: band 1 reply.
        let hex = "01 00 06 00 dd 81 00 23 2d b3 05 00 00 00 01 00 00 00 28 00 00 00 cd 00 00 00 00 00 00 00 03 00 00 00"
            .replacingOccurrences(of: " ", with: "")
        var d = stride(from: 0, to: hex.count, by: 2).map { i -> UInt8 in
            let s = hex.index(hex.startIndex, offsetBy: i)
            return UInt8(hex[s..<hex.index(s, offsetBy: 2)], radix: 16)!
        }
        d += Array(repeating: 0, count: 62 - d.count)
        XCTAssertEqual(Gen1.parseBand(d, n: 1), Band.pk(40, 3, 0.80078125))
        XCTAssertNil(Gen1.parseBand(d, n: 2))
        XCTAssertNil(Gen1.parseSlot(d))
    }

    func testAckMustEchoPayload() {
        let sent = Gen1.bandRecord(0, .pk(40, 3, 0.8))
        var ack = sent
        ack[5] |= 0x80
        XCTAssertTrue(Gen1.acknowledges(ack, sent))
        ack[22] ^= 1
        XCTAssertFalse(Gen1.acknowledges(ack, sent))
        XCTAssertFalse(Gen1.acknowledges(sent, sent)) // no reply bit: not an ack
    }

    func testSlotReply() {
        var d = Gen1.frame(0x5a, 0x81, [0x5a, 0])
        XCTAssertEqual(Gen1.parseSlot(d), .custom)
        d = Gen1.frame(0x5a, 0x81, [0x5a, 5])
        XCTAssertEqual(Gen1.parseSlot(d), .firmware(5))
        XCTAssertNil(Gen1.parseSlot(Gen1.frame(0x5a, 0x01, [0x5a, 0]))) // our own request, not a reply
    }
}

/// A MAY in software: keeps the records it is sent and answers like the cable.
final class FakeMay: Transport {
    var records = Array(repeating: Band.pk(1000, 0, 0.7), count: 9)
    var slot: Int32 = 3
    var pending: [UInt8]?
    var dropAcks = 0
    var garbleBand: Int?
    var corruptEchoes = 0

    func send(_ f: [UInt8]) throws {
        let d = Gen1.dword
        switch (f[4], f[5]) {
        case (0x5a, 0x00): slot = d(f, 14); pending = echo(f)
        case (0x5a, 0x01): pending = Gen1.frame(0x5a, 0x81, [0x5a, slot])
        case (0xdc, 0x00):
            if d(f, 10) == 0, case let i = Int(d(f, 14)) - 1, (0..<9).contains(i) {
                var g = d(f, 30); if g & 0x800000 != 0 { g -= 0x1000000 }
                records[i] = Band(FilterType(rawValue: d(f, 26))!, Double(d(f, 18)), Double(g), Double(d(f, 22)) / 256)
            }
            pending = dropAcks > 0 ? nil : echo(f)
            if dropAcks > 0 { dropAcks -= 1 }
            if corruptEchoes > 0, pending != nil { pending![20] ^= 0xff; corruptEchoes -= 1 }
        case (0xdd, 0x01):
            let n = Int(d(f, 10)), b = records[n - 1]
            let g = Int32(b.gain) < 0 ? 0x1000000 + Int32(b.gain) : Int32(b.gain)
            let echo = garbleBand == n ? Int32(n + 1) : Int32(n)
            pending = Gen1.frame(0xdd, 0x81, [5, echo, Int32(b.freq), Int32(b.q * 256), b.type.rawValue, g])
        default: pending = nil
        }
    }

    /// As the cable does: the frame back with bit 7 of the flag set.
    func echo(_ f: [UInt8]) -> [UInt8] {
        var r = f
        r[5] |= 0x80
        return r
    }

    func receive() throws -> [UInt8] {
        guard let p = pending else { throw DSPError.noReply("fake") }
        return p
    }
}

final class ClientTests: XCTestCase {
    func client(_ may: FakeMay) -> MoondropMay { MoondropMay(connect: { may }, isPresent: nil, lock: nil) }

    func testWriteSwitchesToCustomAndVerifies() throws {
        let may = FakeMay()
        let s = try client(may).write(Library.preset("schranz")!)
        XCTAssertTrue(s.isCustom)
        XCTAssertEqual(s.preset?.id, "schranz")
        XCTAssertEqual(may.slot, 0)
    }

    func testDroppedAckIsRetried() throws {
        let may = FakeMay()
        may.dropAcks = 2
        XCTAssertEqual(try client(may).write(Library.preset("flat")!).preset?.id, "flat")
    }

    func testCorruptedEchoIsResent() throws {
        let may = FakeMay()
        may.corruptEchoes = 3
        XCTAssertEqual(try client(may).write(Library.preset("schranz")!).preset?.id, "schranz")
    }

    func testPersistentlyCorruptedEchoFails() {
        let may = FakeMay()
        may.corruptEchoes = 1000
        XCTAssertThrowsError(try client(may).write(Library.preset("schranz")!)) {
            guard case DSPError.writeIncomplete = $0 else { return XCTFail("\($0)") }
        }
    }

    func testForeignBandReplyIsNotTrusted() {
        let may = FakeMay()
        may.garbleBand = 4
        XCTAssertThrowsError(try client(may).state()) { XCTAssertEqual($0 as? DSPError, .noReply("band 4")) }
    }

    func testWriteWaitsForRestartThenVerifies() throws {
        let may = FakeMay()
        var polls = 0
        // On the bus for 3 polls, gone for 5, back.
        let c = MoondropMay(connect: { may }, isPresent: { polls += 1; return polls <= 3 || polls > 8 }, lock: nil)
        var phases: [String] = []
        let s = try c.write(Library.preset("schranz")!) { if case .sending = $0 {} else { phases.append("\($0)") } }
        XCTAssertEqual(s.preset?.id, "schranz")
        XCTAssertEqual(phases, ["restarting", "verifying"])
        XCTAssertGreaterThan(polls, 8)
    }

    func testCableThatNeverReturnsIsReported() {
        let c = MoondropMay(connect: { FakeMay() }, isPresent: { false }, lock: nil)
        XCTAssertThrowsError(try c.write(Library.preset("flat")!)) { XCTAssertEqual($0 as? DSPError, .unplugged) }
    }

    func testFirmwareSlotIsNotAPreset() throws {
        let may = FakeMay()
        let s = try client(may).state()
        XCTAssertEqual(s.slot, "Reference")
        XCTAssertFalse(s.isCustom)
        XCTAssertNil(s.preset)
    }

    func testOutOfRangeEQIsRefused() {
        var bands = Library.preset("flat")!.bands
        bands[0].gain = 9
        XCTAssertThrowsError(try client(FakeMay()).write(bands, preamp: -9, phase: nil))
    }
}
