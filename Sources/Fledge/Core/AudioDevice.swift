import Foundation
import CoreAudio
import AudioToolbox

/// Small CoreAudio helpers used to pick a specific input/output device
/// (e.g. the built-in speakers and microphone during loopback verification).
enum AudioDeviceUtil {
    static func deviceID(namedContains needle: String, input: Bool) -> AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr, size > 0 else { return nil }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return nil }
        let scope: AudioObjectPropertyScope = input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput
        for id in ids {
            // Must have at least one channel in the requested direction.
            var chAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreamConfiguration,
                mScope: scope,
                mElement: kAudioObjectPropertyElementMain
            )
            var cfgSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &chAddr, 0, nil, &cfgSize) == noErr, cfgSize > 0 else { continue }
            let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(cfgSize), alignment: MemoryLayout<AudioBufferList>.alignment)
            defer { raw.deallocate() }
            guard AudioObjectGetPropertyData(id, &chAddr, 0, nil, &cfgSize, raw) == noErr else { continue }
            let abl = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
            let channels = abl.reduce(0) { $0 + Int($1.mNumberChannels) }
            guard channels > 0 else { continue }
            if let name = name(of: id), name.contains(needle) {
                return id
            }
        }
        return nil
    }

    static func name(of id: AudioDeviceID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfName: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &cfName) == noErr, let cf = cfName else { return nil }
        return cf.takeRetainedValue() as String
    }

    static func setCurrentDevice(_ device: AudioDeviceID, on unit: AudioUnit) {
        var dev = device
        _ = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &dev,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
    }

    /// System default input / output device.
    static func defaultDeviceID(input: Bool) -> AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(
            mSelector: input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr,
              id != 0 else { return nil }
        return id
    }

    /// Make `device` the system default input device. Returns the previous
    /// default when it actually changed (so callers can restore it), or nil if
    /// it was already the default or switching failed.
    ///
    /// Why not `kAudioOutputUnitProperty_CurrentDevice`: setting it on an
    /// `AVAudioEngine` input node after the node was created leaves
    /// AVAudioEngine's cached node format (e.g. 48 kHz) disagreeing with the
    /// HAL unit's real format (44.1 kHz) — the tap then receives no buffers at
    /// all or `installTap` throws a format-mismatch exception. Switching the
    /// system default before creating a fresh engine keeps both in sync.
    static func switchDefaultInputDevice(to device: AudioDeviceID) -> AudioDeviceID? {
        guard let previous = defaultDeviceID(input: true), previous != device else { return nil }
        var dev = device
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil,
                                                UInt32(MemoryLayout<AudioDeviceID>.size), &dev)
        return status == noErr ? previous : nil
    }

    static func restoreDefaultInputDevice(_ device: AudioDeviceID) {
        var dev = device
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        _ = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil,
                                       UInt32(MemoryLayout<AudioDeviceID>.size), &dev)
    }
}
