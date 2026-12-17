import Foundation
import CoreAudio

public struct AudioRoute: Sendable {
    let modelSuffix: String

    public init(vendorID: Int, productID: Int) {
        modelSuffix = String(format: ":%04X:%04X", vendorID, productID)
    }

    public struct Snapshot: Sendable {
        public let uid: String?
        public let wasDefault: Bool
        public let wasSystemDefault: Bool
        public let wasPlaying: Bool
    }

    public func snapshot() -> Snapshot {
        guard let d = output() else { return Snapshot(uid: nil, wasDefault: false, wasSystemDefault: false, wasPlaying: false) }
        return Snapshot(uid: Self.string(d, kAudioDevicePropertyDeviceUID),
                        wasDefault: Self.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) == d,
                        wasSystemDefault: Self.defaultDevice(kAudioHardwarePropertyDefaultSystemOutputDevice) == d,
                        wasPlaying: Self.uint(d, kAudioDevicePropertyDeviceIsRunningSomewhere) != 0)
    }

    public func waitForOutput(timeout: TimeInterval) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if let d = output(), Self.uint(d, kAudioDevicePropertyDeviceIsAlive) != 0 { return true }
            usleep(20_000)
        }
        return false
    }

    public func restore(_ s: Snapshot) {
        guard let d = output() else { return }
        if s.wasDefault, Self.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) != d {
            Self.setDefault(kAudioHardwarePropertyDefaultOutputDevice, d)
        }
        if s.wasSystemDefault, Self.defaultDevice(kAudioHardwarePropertyDefaultSystemOutputDevice) != d {
            Self.setDefault(kAudioHardwarePropertyDefaultSystemOutputDevice, d)
        }
    }

    public struct Parked {
        let fallback: AudioObjectID
        let mute: UInt32?
        let volumes: [UInt32: Float32]
        let snapshot: Snapshot
        let store: ParkStore
    }

    public func park(_ s: Snapshot, store: ParkStore = .standard) -> Parked? {
        guard s.wasDefault, let me = output(), let originalUID = s.uid else { return nil }
        let others = Self.devices().filter { $0 != me && Self.hasOutput($0) && Self.uint($0, kAudioDevicePropertyDeviceIsAlive) != 0 }
        guard let fallback = others.first(where: { Self.uint($0, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeBuiltIn })
                ?? others.first, let fallbackUID = Self.string(fallback, kAudioDevicePropertyDeviceUID) else { return nil }
        let mute = Self.outputMute(fallback)
        var volumes: [UInt32: Float32] = [:]
        if mute == nil {
            for ch in UInt32(0)...2 { if let v = Self.outputVolume(fallback, ch) { volumes[ch] = v } }
            if volumes.isEmpty { return nil }
        }
        let record = ParkRecord(pid: getpid(), originalUID: originalUID, wasSystemDefault: s.wasSystemDefault,
                                fallbackUID: fallbackUID, mute: mute,
                                volumes: Dictionary(uniqueKeysWithValues: volumes.map { (String($0.key), $0.value) }))
        guard store.save(record) else { return nil }
        if mute != nil {
            Self.setOutputMute(fallback, 1)
        } else {
            for ch in volumes.keys { Self.setOutputVolume(fallback, ch, 0) }
        }
        Self.setDefault(kAudioHardwarePropertyDefaultOutputDevice, fallback)
        return Parked(fallback: fallback, mute: mute, volumes: volumes, snapshot: s, store: store)
    }

    public func unpark(_ p: Parked) {
        restore(p.snapshot)
        usleep(400_000)
        if let m = p.mute { Self.setOutputMute(p.fallback, m) }
        for (ch, v) in p.volumes { Self.setOutputVolume(p.fallback, ch, v) }
        p.store.clear()
    }

    @discardableResult
    public static func recoverParked(store: ParkStore = .standard, waitForOutput: TimeInterval = 3) -> Bool {
        guard let r = store.load() else { return false }
        if r.pid != getpid(), kill(r.pid, 0) == 0 || errno == EPERM { return false }
        let all = devices()
        if let fallback = all.first(where: { string($0, kAudioDevicePropertyDeviceUID) == r.fallbackUID }) {
            let end = Date().addingTimeInterval(waitForOutput)
            var original = all.first { string($0, kAudioDevicePropertyDeviceUID) == r.originalUID }
            while original == nil && Date() < end {
                usleep(100_000)
                original = devices().first { string($0, kAudioDevicePropertyDeviceUID) == r.originalUID }
            }
            if let original {
                setDefault(kAudioHardwarePropertyDefaultOutputDevice, original)
                if r.wasSystemDefault { setDefault(kAudioHardwarePropertyDefaultSystemOutputDevice, original) }
                usleep(400_000)
            }
            if let m = r.mute { setOutputMute(fallback, m) }
            for (ch, v) in r.volumes { if let c = UInt32(ch) { setOutputVolume(fallback, c, v) } }
        }
        store.clear()
        return true
    }

    public var isPlaying: Bool {
        guard let d = output() else { return false }
        return Self.uint(d, kAudioDevicePropertyDeviceIsRunningSomewhere) != 0
    }

    func output() -> AudioObjectID? {
        Self.devices().first { d in
            Self.string(d, kAudioDevicePropertyModelUID)?.hasSuffix(modelSuffix) == true && Self.hasOutput(d)
        }
    }

    static func address(_ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func devices() -> [AudioObjectID] {
        var a = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static func hasOutput(_ d: AudioObjectID) -> Bool {
        var a = address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(d, &a, 0, nil, &size) == noErr && size > 0
    }

    static func string(_ d: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
        var a = address(sel)
        var v: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(d, &a, 0, nil, &size, &v) == noErr, let s = v?.takeRetainedValue() else { return nil }
        return s as String
    }

    static func uint(_ d: AudioObjectID, _ sel: AudioObjectPropertySelector) -> UInt32 {
        var a = address(sel)
        var v: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(d, &a, 0, nil, &size, &v) == noErr ? v : 0
    }

    static func defaultDevice(_ sel: AudioObjectPropertySelector) -> AudioObjectID {
        var a = address(sel)
        var v = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &v)
        return v
    }

    static func outputMute(_ d: AudioObjectID) -> UInt32? {
        var a = address(kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput)
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(d, &a), AudioObjectIsPropertySettable(d, &a, &settable) == noErr, settable.boolValue else { return nil }
        var v: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(d, &a, 0, nil, &size, &v) == noErr ? v : nil
    }

    static func setOutputMute(_ d: AudioObjectID, _ v: UInt32) {
        var a = address(kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput)
        var v = v
        AudioObjectSetPropertyData(d, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v)
    }

    static func outputVolume(_ d: AudioObjectID, _ ch: UInt32) -> Float32? {
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar, mScope: kAudioObjectPropertyScopeOutput, mElement: ch)
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(d, &a), AudioObjectIsPropertySettable(d, &a, &settable) == noErr, settable.boolValue else { return nil }
        var v: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectGetPropertyData(d, &a, 0, nil, &size, &v) == noErr ? v : nil
    }

    static func setOutputVolume(_ d: AudioObjectID, _ ch: UInt32, _ v: Float32) {
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar, mScope: kAudioObjectPropertyScopeOutput, mElement: ch)
        var v = v
        AudioObjectSetPropertyData(d, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
    }

    static func setDefault(_ sel: AudioObjectPropertySelector, _ d: AudioObjectID) {
        var a = address(sel)
        var v = d
        AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &v)
    }
}

public struct ParkRecord: Codable, Equatable, Sendable {
    public var pid: Int32
    public var originalUID: String
    public var wasSystemDefault: Bool
    public var fallbackUID: String
    public var mute: UInt32?
    public var volumes: [String: Float32]

    public init(pid: Int32, originalUID: String, wasSystemDefault: Bool, fallbackUID: String, mute: UInt32?, volumes: [String: Float32]) {
        self.pid = pid
        self.originalUID = originalUID
        self.wasSystemDefault = wasSystemDefault
        self.fallbackUID = fallbackUID
        self.mute = mute
        self.volumes = volumes
    }
}

public struct ParkStore: Sendable {
    public let url: URL

    public init(url: URL) { self.url = url }

    public static let standard = ParkStore(
        url: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("mac-eq", isDirectory: true)
            .appendingPathComponent("parked-output.json"))

    @discardableResult
    public func save(_ r: ParkRecord) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(r).write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    public func load() -> ParkRecord? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let r = try? JSONDecoder().decode(ParkRecord.self, from: data) else {
            clear()
            return nil
        }
        return r
    }

    public func clear() { try? FileManager.default.removeItem(at: url) }
}
