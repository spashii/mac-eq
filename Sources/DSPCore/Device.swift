import Foundation

public struct DeviceInfo: Sendable, Equatable {
    public let id: String
    public let name: String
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

public struct DeviceState: Equatable, Sendable {
    public let slot: String
    public let isCustom: Bool
    public let bank: [Band]
    let normalise: @Sendable ([Band]) -> [Band]

    public init(slot: String, isCustom: Bool, bank: [Band], normalise: @escaping @Sendable ([Band]) -> [Band]) {
        self.slot = slot
        self.isCustom = isCustom
        self.bank = bank
        self.normalise = normalise
    }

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

public protocol DSPDevice: AnyObject {
    var info: DeviceInfo { get }
    var trace: ((String, [UInt8]) -> Void)? { get set }
    func state() throws -> DeviceState
    func write(_ bands: [Band], preamp: Double, phase: ((WritePhase) -> Void)?) throws -> DeviceState
}

public extension DSPDevice {
    func write(_ p: Preset, phase: ((WritePhase) -> Void)? = nil) throws -> DeviceState {
        try write(p.bands, preamp: p.preamp, phase: phase)
    }
}

public protocol DevicePlugin {
    static var info: DeviceInfo { get }
    static func open() -> DSPDevice
}
