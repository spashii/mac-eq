import XCTest
import DSPCore
@testable import AppCore

private let may = DeviceInfo(id: "moondrop-may", name: "Moondrop MAY", vendorID: 0x35D8, productID: 0x1497,
                             limits: Limits(bands: 9, freq: 20...20000, gain: -12...3, q: 0.2...10))
private let schranz = Library.preset("schranz")!
private let flat = Library.preset("flat")!

private func state(custom: Bool = true, bank: [Band], slot: String = "Custom EQ") -> DeviceState {
    DeviceState(slot: slot, isCustom: custom, bank: bank) { $0 }
}

/// Runs events through the reducer, collecting effects.
private func replay(_ events: [Event], from s: AppState = AppState()) -> (AppState, [Effect]) {
    events.reduce((s, [Effect]())) { acc, e in
        let (n, fx) = reduce(acc.0, e)
        return (n, acc.1 + fx)
    }
}

final class AppStateTests: XCTestCase {
    func testStartsLookingForDevice() {
        XCTAssertEqual(AppState().status.text, "Looking for device")
        XCTAssertFalse(AppState().canSelect)
    }

    func testPlugInReadsTheDevice() {
        let (s, fx) = replay([.presence(may)])
        XCTAssertEqual(fx, [Effect.read(may)])
        XCTAssertEqual(s.status.tone, Tone.ok)
        XCTAssertFalse(s.canSelect) // until the read is back
        let (s2, _) = replay([.readFinished(.success(state(bank: schranz.bands)))], from: s)
        XCTAssertEqual(s2.active, schranz)
        XCTAssertTrue(s2.canSelect)
        XCTAssertNil(s2.playing)
    }

    func testUnplugClearsTheDevice() {
        let (s, _) = replay([.presence(may), .readFinished(.success(state(bank: flat.bands))), .presence(nil)])
        XCTAssertEqual(s.status.text, "Not connected")
        XCTAssertNil(s.active)
        XCTAssertFalse(s.canSelect)
    }

    func testWriteIgnoresPresenceFlickerAndRechecksAfter() {
        let (s, fx) = replay([
            .presence(may), .readFinished(.success(state(bank: flat.bands))),
            .select(schranz), .writePhase(.restarting), .presence(nil), .presence(may), .writePhase(.verifying),
        ])
        XCTAssertEqual(s.status.text, "Verifying")
        XCTAssertEqual(s.writing, schranz)
        XCTAssertEqual(fx, [Effect.read(may), Effect.write(may, schranz)])
        let (done, fx2) = replay([.writeFinished(.success(state(bank: schranz.bands)), playbackResumed: true)], from: s)
        XCTAssertEqual(done.active, schranz)
        XCTAssertEqual(done.status.text, "Connected")
        XCTAssertNil(done.notice)
        XCTAssertEqual(fx2, [Effect.checkPresence])
    }

    func testOneWriteAtATime() {
        let (s, fx) = replay([.presence(may), .readFinished(.success(state(bank: flat.bands))), .select(schranz), .select(flat)])
        XCTAssertEqual(s.writing, schranz)
        XCTAssertEqual(fx.filter { if case .write = $0 { return true } else { return false } }.count, 1)
    }

    func testFailedWriteShowsWhyAndReestablishes() {
        let (s, fx) = replay([
            .presence(may), .readFinished(.success(state(bank: flat.bands))), .select(schranz),
            .writeFinished(.failure(Failure(message: "Device disconnected")), playbackResumed: true),
        ])
        XCTAssertEqual(s.notice, Notice(.error, "Device disconnected"))
        XCTAssertEqual(s.status.text, "Looking for device")
        XCTAssertEqual(fx.last, Effect.checkPresence)
        // The watcher answers; the device is read again.
        let (s2, fx2) = replay([.presence(may)], from: s)
        XCTAssertEqual(fx2, [Effect.read(may)])
        XCTAssertEqual(s2.status.text, "Connected")
    }

    func testPlaybackThatDidNotResumeIsMentioned() {
        let (s, _) = replay([
            .presence(may), .readFinished(.success(state(bank: flat.bands))), .select(schranz),
            .writeFinished(.success(state(bank: schranz.bands)), playbackResumed: false),
        ])
        XCTAssertEqual(s.notice?.kind, Notice.Kind.info)
    }

    func testReadFailureOffersRetry() {
        let (s, _) = replay([.presence(may), .readFinished(.failure(Failure(message: "No answer")))])
        XCTAssertEqual(s.notice?.action, Notice.Action.retryRead)
        let (s2, fx) = replay([.retryRead], from: s)
        XCTAssertEqual(fx, [Effect.read(may)])
        XCTAssertNil(s2.notice)
    }

    func testAccessDenied() {
        let (s, fx) = replay([.presence(may), .readFinished(.failure(Failure(message: "x", accessDenied: true)))])
        XCTAssertEqual(s.status.text, "No access")
        XCTAssertEqual(s.notice?.action, Notice.Action.openPrivacySettings)
        XCTAssertEqual(fx.last, Effect.requestAccess)
    }

    func testBuiltInTuningIsShown() {
        let (s, _) = replay([.presence(may), .readFinished(.success(state(custom: false, bank: flat.bands, slot: "Harman Style")))])
        XCTAssertEqual(s.playing, "Built-in Harman Style")
        XCTAssertNil(s.active)
        XCTAssertEqual(s.curve, AppState.Curve.none)
    }

    func testUnknownCustomEQIsDrawn() {
        var odd = flat.bands
        odd[0] = .pk(60, -3, 1)
        let (s, _) = replay([.presence(may), .readFinished(.success(state(bank: odd)))])
        XCTAssertEqual(s.playing, "Custom EQ")
        XCTAssertEqual(s.curve, AppState.Curve.custom(odd))
    }

    func testHoverPreviewsWithoutChangingTheDevice() {
        let (s, fx) = replay([.presence(may), .readFinished(.success(state(bank: flat.bands))), .hover("schranz")])
        XCTAssertEqual(s.curve, AppState.Curve.preset(schranz))
        XCTAssertEqual(s.active, flat)
        XCTAssertEqual(fx, [Effect.read(may)])
    }
}
