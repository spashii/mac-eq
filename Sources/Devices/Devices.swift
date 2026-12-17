import DSPCore
import MoondropMay

/// Every supported device. Add a plugin here to support another model.
public enum Devices {
    public static let plugins: [DevicePlugin.Type] = [MoondropMayPlugin.self]

    public static var supported: [DeviceInfo] { plugins.map { $0.info } }

    /// The first supported device on the bus, if any.
    public static func connected() -> DevicePlugin.Type? {
        plugins.first { HIDDiscovery.isPresent(vendorID: $0.info.vendorID, productID: $0.info.productID) }
    }

    public static func watcher() -> HIDDiscovery.Watcher {
        HIDDiscovery.Watcher(supported.map { ($0.vendorID, $0.productID) })
    }
}
