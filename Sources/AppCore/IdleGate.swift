import Foundation

public final class IdleGate {
    private var repeating: (() -> Void)?
    private var once: [() -> Void] = []
    private var idle = true

    public init() {}

    public var isIdle: Bool { idle }

    public func run(_ action: @escaping () -> Void) {
        repeating = action
        if idle { action() }
    }

    public func runOnce(_ action: @escaping () -> Void) {
        if idle { action() } else { once.append(action) }
    }

    public func set(idle now: Bool) {
        let was = idle
        idle = now
        guard now, !was else { return }
        let pending = once
        once = []
        pending.forEach { $0() }
        repeating?()
    }
}
