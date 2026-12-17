import Foundation
import CoreAudio

/// The device's audio output, as CoreAudio sees it.
///
/// Devices that restart after saving drop off USB, and macOS moves the default output to
/// another device in the meantime. When the device comes back its control interface is
/// ready before its audio interface. `AudioRoute` lets a write wait for the audio interface,
/// put the default output back, and tell whether playback resumed.
public struct AudioRoute: Sendable {
    let modelSuffix: String

    /// Matches CoreAudio's model UID, which for USB audio ends in ":VID:PID" (e.g. "MAY:35D8:1497").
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

    /// Waits until the output device is back and alive.
    public func waitForOutput(timeout: TimeInterval) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if let d = output(), Self.uint(d, kAudioDevicePropertyDeviceIsAlive) != 0 { return true }
            usleep(20_000)
        }
        return false
    }

    /// Makes the device the default output again if it was before.
    public func restore(_ s: Snapshot) {
        guard let d = output() else { return }
        if s.wasDefault, Self.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) != d {
            Self.setDefault(kAudioHardwarePropertyDefaultOutputDevice, d)
        }
        if s.wasSystemDefault, Self.defaultDevice(kAudioHardwarePropertyDefaultSystemOutputDevice) != d {
            Self.setDefault(kAudioHardwarePropertyDefaultSystemOutputDevice, d)
        }
    }

    /// Output moved to a muted stand-in device while the device restarts.
    public struct Parked {
        let fallback: AudioObjectID
        let mute: UInt32?
        let volumes: [UInt32: Float32]
        let snapshot: Snapshot
    }

    /// If the device is the default output, moves the default to another output device with
    /// its sound off, so players switch once, on our terms, instead of racing the restart
    /// (macOS bounces the default to another device and back within ~0.3 s, and some players,
    /// Chromium-based browsers among them, sometimes stop for good in that bounce).
    public func park(_ s: Snapshot) -> Parked? {
        guard s.wasDefault, let me = output() else { return nil }
        let others = Self.devices().filter { $0 != me && Self.hasOutput($0) && Self.uint($0, kAudioDevicePropertyDeviceIsAlive) != 0 }
        // Prefer the built-in output; it is always there on laptops.
        guard let fallback = others.first(where: { Self.uint($0, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeBuiltIn })
                ?? others.first else { return nil }
        let mute = Self.outputMute(fallback)
        var volumes: [UInt32: Float32] = [:]
        if mute != nil {
            Self.setOutputMute(fallback, 1)
        } else {
            for ch in UInt32(0)...2 { if let v = Self.outputVolume(fallback, ch) { volumes[ch] = v; Self.setOutputVolume(fallback, ch, 0) } }
            if volumes.isEmpty { return nil } // can't silence it: don't send sound to it
        }
        Self.setDefault(kAudioHardwarePropertyDefaultOutputDevice, fallback)
        return Parked(fallback: fallback, mute: mute, volumes: volumes, snapshot: s)
    }

    /// Moves the default output back to the device and restores the stand-in's sound.
    public func unpark(_ p: Parked) {
        restore(p.snapshot)
        usleep(400_000) // let players move before the stand-in can make sound again
        if let m = p.mute { Self.setOutputMute(p.fallback, m) }
        for (ch, v) in p.volumes { Self.setOutputVolume(p.fallback, ch, v) }
    }

    /// Whether any app is playing through the device.
    public var isPlaying: Bool {
        guard let d = output() else { return false }
        return Self.uint(d, kAudioDevicePropertyDeviceIsRunningSomewhere) != 0
    }

    // MARK: CoreAudio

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
