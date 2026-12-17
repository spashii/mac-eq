import Foundation

/// A supported device model. One plugin per model.
public struct DeviceInfo: Sendable, Equatable {
    public let id: String          // "moondrop-may"
    public let name: String        // "Moondrop MAY"
    public let vendorID: Int
    public let productID: Int
    public let limits: Limits

    public init(id: String, name: String, vendorID: Int, productID: Int, limits: Limits) {
        self.id = id
        self.name = name
        self.vendorID = vendorID
        self.productID = productID
        self.limits = limits
    }

    public static func == (a: DeviceInfo, b: DeviceInfo) -> Bool { a.id == b.id }
}

/// What a device holds right now.
public struct DeviceState: Equatable, Sendable {
    /// Name of the active slot ("Custom EQ", or a firmware tuning).
    public let slot: String
    /// Whether the active slot is the writable one.
    public let isCustom: Bool
    /// The writable bank, as the device reports it.
    public let bank: [Band]
    /// The bank as it would read back if `written` had been written (rounding included).
    let normalise: @Sendable ([Band]) -> [Band]

    public init(slot: String, isCustom: Bool, bank: [Band], normalise: @escaping @Sendable ([Band]) -> [Band]) {
        self.slot = slot
        self.isCustom = isCustom
        self.bank = bank
        self.normalise = normalise
    }

    /// The library preset that is active on the device, if any.
    public var preset: Preset? {
        guard isCustom else { return nil }
        return Library.presets.first { normalise($0.bands) == bank }
    }

    public static func == (a: DeviceState, b: DeviceState) -> Bool {
        a.slot == b.slot && a.isCustom == b.isCustom && a.bank == b.bank
    }
}

public enum WritePhase: Sendable, Equatable {
    case sending(Double)
    case restarting
    case verifying
}

/// One connected device. Calls are synchronous: use one background thread.
public protocol DSPDevice: AnyObject {
    var info: DeviceInfo { get }
    /// Every frame sent (">") and received ("<"), for debugging.
    var trace: ((String, [UInt8]) -> Void)? { get set }
    func state() throws -> DeviceState
    /// Writes the EQ and returns the state read back afterwards. Throws unless it matches.
    func write(_ bands: [Band], preamp: Double, phase: ((WritePhase) -> Void)?) throws -> DeviceState
}

public extension DSPDevice {
    func write(_ p: Preset, phase: ((WritePhase) -> Void)? = nil) throws -> DeviceState {
        try write(p.bands, preamp: p.preamp, phase: phase)
    }
}

/// A device model's driver.
public protocol DevicePlugin {
    static var info: DeviceInfo { get }
    static func open() -> DSPDevice
}
