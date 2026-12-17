import AVFoundation
import CoreAudio

public enum AudioInputDeviceSelection {
    public static func defaultInputID() -> AudioDeviceID? {
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = property(kAudioHardwarePropertyDefaultInputDevice)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr,
              id != kAudioObjectUnknown else { return nil }
        return id
    }

    public static func builtInInputIDs() -> [AudioDeviceID] {
        var address = property(kAudioHardwarePropertyDevices)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        let stride = UInt32(MemoryLayout<AudioDeviceID>.stride)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr,
              size >= stride, size.isMultiple(of: stride) else { return [] }
        var devices = [AudioDeviceID](repeating: kAudioObjectUnknown, count: Int(size / stride))
        let status = devices.withUnsafeMutableBytes { buffer in
            AudioObjectGetPropertyData(system, &address, 0, nil, &size, buffer.baseAddress!)
        }
        guard status == noErr else { return [] }
        return devices.prefix(Int(size / stride)).filter(isBuiltInInput)
    }

    public static func builtInCaptureDevice(in candidates: [AVCaptureDevice]) -> AVCaptureDevice? {
        let builtInIDs = Set(builtInInputIDs().compactMap(uid))
        return candidates.first { $0.isConnected && !$0.isSuspended && builtInIDs.contains($0.uniqueID) }
    }

    private static func isBuiltInInput(_ id: AudioDeviceID) -> Bool {
        var transport = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = property(kAudioDevicePropertyTransportType)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &transport) == noErr,
              transport == kAudioDeviceTransportTypeBuiltIn else { return false }

        var alive = UInt32(0)
        address = property(kAudioDevicePropertyDeviceIsAlive)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &alive) == noErr, alive != 0 else { return false }
        address = property(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
        return AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr && size > 0
    }

    private static func uid(_ id: AudioDeviceID) -> String? {
        var result = "" as CFString
        var size = UInt32(MemoryLayout<CFString>.size)
        var address = property(kAudioDevicePropertyDeviceUID)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &result) == noErr else { return nil }
        return result as String
    }

    private static func property(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMaster)
    }
}
