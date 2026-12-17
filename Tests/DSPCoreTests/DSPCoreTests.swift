import XCTest
@testable import DSPCore

private let reference: [String: Any] = {
    let url = Bundle.module.url(forResource: "reference", withExtension: "json", subdirectory: "Resources")!
    return try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
}()

private func band(_ v: Any) -> Band {
    let d = v as! [String: Any]
    let type: FilterType = ["PK": .peak, "LSQ": .lowShelf, "HSQ": .highShelf][d["type"] as! String]!
    return Band(type, (d["freq"] as! NSNumber).doubleValue, (d["gain"] as! NSNumber).doubleValue, (d["q"] as! NSNumber).doubleValue)
}

final class DSPTests: XCTestCase {
    func testMagnitudeMatchesReference() {
        let mag = reference["mag"] as! [[Any]]
        XCTAssertFalse(mag.isEmpty)
        for m in mag {
            let b = band(m[0]), f = (m[1] as! NSNumber).doubleValue, want = (m[2] as! NSNumber).doubleValue
            XCTAssertEqual(DSP.magnitude(b, at: f), want, accuracy: 1e-9, "\(b) at \(f)")
        }
    }

    func testCombinedAndPeakMatchReference() {
        let mag = reference["mag"] as! [[Any]]
        var model = stride(from: 0, to: mag.count, by: 5).map { band(mag[$0][0]) }
        model += Array(repeating: Band.pk(1000, 0, 1), count: 4)
        for c in reference["combined"] as! [[NSNumber]] {
            XCTAssertEqual(DSP.response(model, at: c[0].doubleValue), c[1].doubleValue, accuracy: 1e-9)
        }
        let peak = reference["peak"] as! [String: NSNumber]
        XCTAssertEqual(DSP.peak(model).db, peak["p"]!.doubleValue, accuracy: 1e-9)
    }

    func testHeadroomMatchesReference() {
        for h in reference["headroom"] as! [[NSNumber]] {
            XCTAssertEqual(DSP.headroom(h[0].doubleValue), h[1].doubleValue, accuracy: 1e-12, "peak \(h[0])")
        }
    }

    func testPresetsNeverClip() throws {
        for p in Library.presets {
            try Limits(bands: 9, freq: 20...20000, gain: -12...3, q: 0.2...10).check(p.bands)
            guard p.id != "flat" else { continue }
            XCTAssertLessThanOrEqual(DSP.storedPeak(p.bands) + p.preamp, -DSP.margin + 1e-9, p.id)
        }
        XCTAssertEqual(Library.preset("flat")!.preamp, 0)
    }

    func testStoredResponseMatchesExactResponse() {
        let bands = Library.preset("schranz")!.bands
        for f in [40.0, 110, 1000, 12000] {
            XCTAssertEqual(DSP.storedResponse(bands, at: f, fs: 48000), DSP.response(bands, at: f), accuracy: 0.05, "\(f) Hz")
        }
    }
}

