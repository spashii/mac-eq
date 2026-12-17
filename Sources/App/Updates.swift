import Foundation
import Sparkle
import AppCore

final class Updates: NSObject, ObservableObject, SPUUpdaterDelegate {
    @Published private(set) var canCheck = false
    private let gate: IdleGate
    private var controller: SPUStandardUpdaterController!
    private var observation: NSKeyValueObservation?

    init(gate: IdleGate) {
        self.gate = gate
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        canCheck = controller.updater.canCheckForUpdates
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.new]) { [weak self] _, change in
            let value = change.newValue ?? false
            DispatchQueue.main.async { self?.canCheck = value }
        }
    }

    func check() {
        controller.checkForUpdates(nil)
    }

    func feedParameters(for updater: SPUUpdater, sendingSystemProfile: Bool) -> [[String: String]] {
        UserDefaults.standard.bool(forKey: "OwnerMac") ? [["key": "self", "value": "1"]] : []
    }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        gate.run(immediateInstallHandler)
        return true
    }

    #if TEST_FEED
    func feedURLString(for updater: SPUUpdater) -> String? {
        UserDefaults.standard.string(forKey: "TestFeedURL")
    }
    #endif
}
