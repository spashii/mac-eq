import Foundation
import DSPCore

public struct AppState: Equatable {
    public enum Connection: Equatable {
        case searching
        case absent
        case noAccess
        case present(DeviceInfo)
    }

    public enum Reading: Equatable {
        case unknown
        case loading
        case loaded(DeviceState)
        case failed(String)
    }

    public enum Activity: Equatable {
        case idle
        case writing(Preset, WritePhase)
    }

    public var connection: Connection = .searching
    public var reading: Reading = .unknown
    public var activity: Activity = .idle
    public var hovered: String?
    public var notice: Notice?

    public init() {}
}

public struct Notice: Equatable {
    public enum Kind: Equatable { case error, info }
    public let kind: Kind
    public let text: String
    public let action: Action?

    public enum Action: Equatable { case retryRead, openPrivacySettings }

    public init(_ kind: Kind, _ text: String, action: Action? = nil) {
        self.kind = kind
        self.text = text
        self.action = action
    }
}

public enum Event: Equatable {
    case presence(DeviceInfo?)
    case accessDenied
    case readFinished(Result<DeviceState, Failure>)
    case retryRead
    case select(Preset)
    case writePhase(WritePhase)
    case writeFinished(Result<DeviceState, Failure>, playbackResumed: Bool)
    case hover(String?)
}

public struct Failure: Error, Equatable {
    public let message: String
    public let accessDenied: Bool

    public init(_ e: Error) {
        message = (e as? LocalizedError)?.errorDescription ?? "\(e)"
        accessDenied = (e as? DSPError) == .accessDenied
    }

    public init(message: String, accessDenied: Bool = false) {
        self.message = message
        self.accessDenied = accessDenied
    }
}

public enum Effect: Equatable {
    case read(DeviceInfo)
    case write(DeviceInfo, Preset)
    case checkPresence
    case requestAccess
}

public func reduce(_ s: AppState, _ e: Event) -> (AppState, [Effect]) {
    var s = s
    switch (e, s.activity) {

    case (.presence, .writing):
        return (s, [])

    case (.presence(let info), .idle):
        let next: AppState.Connection = info.map { .present($0) } ?? .absent
        guard next != s.connection else { return (s, []) }
        s.connection = next
        s.notice = nil
        guard let info else { s.reading = .unknown; return (s, []) }
        s.reading = .loading
        return (s, [.read(info)])

    case (.accessDenied, _):
        s.connection = .noAccess
        s.reading = .unknown
        s.notice = Notice(.error, "Allow mac-eq in System Settings › Privacy & Security › Input Monitoring.",
                          action: .openPrivacySettings)
        return (s, [.requestAccess])

    case (.readFinished(.success(let state)), _):
        s.reading = .loaded(state)
        if s.notice?.action == .retryRead { s.notice = nil }
        return (s, [])

    case (.readFinished(.failure(let f)), _):
        if f.accessDenied { return reduce(s, .accessDenied) }
        s.reading = .failed(f.message)
        s.notice = Notice(.error, f.message, action: .retryRead)
        return (s, [])

    case (.retryRead, .idle):
        guard case .present(let info) = s.connection else { return (s, []) }
        s.reading = .loading
        s.notice = nil
        return (s, [.read(info)])

    case (.select(let p), .idle):
        guard case .present(let info) = s.connection, s.reading != .loading else { return (s, []) }
        s.activity = .writing(p, .sending(0))
        s.notice = nil
        return (s, [.write(info, p)])

    case (.writePhase(let ph), .writing(let p, _)):
        s.activity = .writing(p, ph)
        return (s, [])

    case (.writeFinished(let r, let resumed), .writing):
        s.activity = .idle
        switch r {
        case .success(let state):
            s.reading = .loaded(state)
            if !resumed { s.notice = Notice(.info, "Playback stopped during the restart. Press play to resume.") }
            return (s, [.checkPresence])
        case .failure(let f):
            if f.accessDenied { return reduce(s, .accessDenied) }
            s.notice = Notice(.error, f.message)
            s.connection = .searching
            s.reading = .unknown
            return (s, [.checkPresence])
        }

    case (.hover(let id), _):
        s.hovered = id
        return (s, [])

    default:
        return (s, [])
    }
}

public enum Tone: Equatable { case neutral, ok, problem, busy }

public extension AppState {
    var device: DeviceInfo? {
        if case .present(let d) = connection { return d }
        return nil
    }

    var loaded: DeviceState? {
        if case .loaded(let d) = reading { return d }
        return nil
    }

    var active: Preset? { loaded?.preset }

    var writing: Preset? {
        if case .writing(let p, _) = activity { return p }
        return nil
    }

    var status: (tone: Tone, text: String) {
        if case .writing(_, let ph) = activity {
            switch ph {
            case .sending(let f): return (.busy, "Writing \(Int(f * 100))%")
            case .restarting: return (.busy, "Device restarting")
            case .verifying: return (.busy, "Verifying")
            }
        }
        switch connection {
        case .searching: return (.neutral, "Looking for device")
        case .absent: return (.problem, "Not connected")
        case .noAccess: return (.problem, "No access")
        case .present: return (.ok, "Connected")
        }
    }

    var playing: String? {
        guard writing == nil, let st = loaded else { return nil }
        if !st.isCustom { return "Built-in \(st.slot)" }
        return st.preset == nil ? "Custom EQ" : nil
    }

    enum Curve: Equatable {
        case none
        case preset(Preset)
        case custom([Band])
    }

    var curve: Curve {
        if let h = hovered, let p = Library.preset(h) { return .preset(p) }
        if let p = writing { return .preset(p) }
        if let p = active { return .preset(p) }
        if let st = loaded, st.isCustom { return .custom(st.bank) }
        return .none
    }

    var canSelect: Bool {
        device != nil && activity == .idle && reading != .loading
    }
}
