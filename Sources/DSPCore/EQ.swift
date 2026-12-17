import Foundation

public enum FilterType: Int32, Sendable, CaseIterable {
    case peak = 0, lowShelf = 1, highShelf = 2

    public var code: String {
        switch self {
        case .peak: "PK"
        case .lowShelf: "LS"
        case .highShelf: "HS"
        }
    }
}

public struct Band: Equatable, Sendable, CustomStringConvertible {
    public var type: FilterType
    public var freq: Double
    public var gain: Double
    public var q: Double

    public init(_ type: FilterType, _ freq: Double, _ gain: Double, _ q: Double) {
        self.type = type
        self.freq = freq
        self.gain = gain
        self.q = q
    }

    public static func pk(_ f: Double, _ g: Double, _ q: Double) -> Band { Band(.peak, f, g, q) }
    public static func ls(_ f: Double, _ g: Double, _ q: Double) -> Band { Band(.lowShelf, f, g, q) }
    public static func hs(_ f: Double, _ g: Double, _ q: Double) -> Band { Band(.highShelf, f, g, q) }

    public var description: String {
        String(format: "%@ %5.0f Hz %+5.1f dB Q %.2f", type.code, freq, gain, q)
    }
}

/// What a device accepts.
public struct Limits: Sendable {
    public let bands: Int
    public let freq: ClosedRange<Double>
    public let gain: ClosedRange<Double>
    public let q: ClosedRange<Double>

    public init(bands: Int, freq: ClosedRange<Double>, gain: ClosedRange<Double>, q: ClosedRange<Double>) {
        self.bands = bands
        self.freq = freq
        self.gain = gain
        self.q = q
    }

    public func check(_ eq: [Band]) throws {
        guard eq.count == bands else { throw DSPError.invalidEQ("needs \(bands) bands, got \(eq.count)") }
        for (i, b) in eq.enumerated() {
            guard freq.contains(b.freq) else { throw DSPError.invalidEQ("band \(i + 1): frequency \(b.freq) Hz out of range") }
            guard gain.contains(b.gain) else { throw DSPError.invalidEQ("band \(i + 1): gain \(b.gain) dB out of range") }
            guard q.contains(b.q) else { throw DSPError.invalidEQ("band \(i + 1): Q \(b.q) out of range") }
        }
    }
}

public struct Preset: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let bands: [Band]

    public init(id: String, name: String, bands: [Band]) {
        self.id = id
        self.name = name
        self.bands = bands
    }

    /// Headroom so the curve can't clip.
    public var preamp: Double { DSP.headroom(DSP.truePeak(bands)) }
}

public enum Library {
    public static let presets: [Preset] = [
        Preset(id: "flat", name: "Flat", bands: [
            .pk(60, 0, 0.7), .pk(150, 0, 0.7), .pk(400, 0, 0.7), .pk(1000, 0, 0.7), .pk(2500, 0, 0.7),
            .pk(4000, 0, 0.7), .pk(6000, 0, 0.7), .pk(8000, 0, 0.7), .pk(12000, 0, 0.7),
        ]),
        Preset(id: "schranz", name: "Schranz", bands: [
            .pk(40, 3, 0.8),     // sub weight
            .pk(65, 3, 1.0),     // kick body
            .ls(110, 3, 0.7),    // low-end lift
            .pk(300, -2, 0.9),   // mud cut, fast kicks stay apart
            .pk(1000, 0, 0.7),
            .pk(3500, -2, 1.2),  // tame distorted loops
            .pk(5900, 0, 0.7),
            .pk(7300, 0, 0.7),
            .pk(12000, 1, 0.8),  // hat air
        ]),
        Preset(id: "less-bass", name: "Less bass", bands: [
            // For bass-heavy IEMs or bass-heavy mixes.
            .ls(150, -5, 0.7),
            .pk(60, -1, 0.9),
            .pk(400, 0, 0.7), .pk(1000, 0, 0.7), .pk(2500, 0, 0.7),
            .pk(4000, 0, 0.7), .pk(6000, 0, 0.7), .pk(8000, 0, 0.7), .pk(12000, 0, 0.7),
        ]),
        Preset(id: "vocal", name: "Vocal", bands: [
            // Voices forward: podcasts, calls, singers.
            .ls(120, -2, 0.7),
            .pk(250, -2, 1.0),    // boxiness
            .pk(1000, 1, 0.9),
            .pk(2500, 3, 1.0),    // presence
            .pk(4500, 1, 1.4),
            .pk(7500, -2, 2.0),   // sibilance
            .pk(6000, 0, 0.7), .pk(10000, 0, 0.7), .pk(14000, 0, 0.7),
        ]),
        Preset(id: "bright", name: "Bright", bands: [
            // More detail and air.
            .ls(100, -1, 0.7),
            .pk(3000, 1, 1.0),
            .hs(6000, 3, 0.7),
            .pk(12000, 2, 0.8),
            .pk(400, 0, 0.7), .pk(1000, 0, 0.7), .pk(2000, 0, 0.7), .pk(8000, 0, 0.7), .pk(16000, 0, 0.7),
        ]),
        Preset(id: "warm", name: "Warm", bands: [
            // Softer treble, fuller low mids: long sessions, harsh recordings.
            .ls(150, 2, 0.7),
            .pk(300, 1, 0.9),
            .pk(3000, -2, 1.0),
            .hs(6000, -4, 0.7),
            .pk(8000, -1, 2.0),
            .pk(60, 0, 0.7), .pk(1000, 0, 0.7), .pk(12000, 0, 0.7), .pk(16000, 0, 0.7),
        ]),
    ]

    public static func preset(_ id: String) -> Preset? { presets.first { $0.id == id } }
}

public enum DSPError: Error, LocalizedError, Equatable {
    case notConnected
    case accessDenied
    case busy
    case unplugged
    case noReply(String)
    case invalidEQ(String)
    case writeIncomplete(sent: Int, acked: Int)
    case verifyFailed(bands: [Int])

    public var errorDescription: String? {
        switch self {
        case .notConnected: "No supported device connected"
        case .accessDenied: "No access. Allow this app in System Settings › Privacy & Security › Input Monitoring"
        case .busy: "Another app is using the device. Close it and try again"
        case .unplugged: "Device disconnected. Plug it in and write again"
        case .noReply(let what): "No answer from the device (\(what)). Close other EQ apps or replug it"
        case .invalidEQ(let why): "Invalid EQ: \(why)"
        case .writeIncomplete(let sent, let acked): "Write stopped after \(acked) of \(sent) frames. Write again"
        case .verifyFailed(let bands): "Read-back differs on band \(bands.map(String.init).joined(separator: ", ")). Write again"
        }
    }
}
