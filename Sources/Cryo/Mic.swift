import AVFoundation
import CoreAudio

/// Input devices, and the one Cryo records from (Settings, or the system default).
enum Mic {
    struct Device {
        let id: AudioDeviceID
        let uid: String
        let name: String
    }

    /// The chosen mic's UID, or nil to follow the system default.
    static var choice: String? {
        get { UserDefaults.standard.string(forKey: "mic") }
        set { UserDefaults.standard.set(newValue, forKey: "mic") }
    }

    static var all: [Device] {
        var size: UInt32 = 0
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size)
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids)
        return ids.compactMap { id in
            // Only real inputs: skip outputs and aggregates (including Cryo's own while recording).
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
            var bytes: UInt32 = 0
            AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &bytes)
            var transport: UInt32 = 0
            guard bytes > 0, get(id, kAudioDevicePropertyTransportType, &transport) == noErr,
                  transport != kAudioDeviceTransportTypeAggregate, transport != kAudioDeviceTransportTypeVirtual else { return nil }
            return device(id)
        }
    }

    /// What recording will use: the chosen mic while it's plugged in, otherwise the system default.
    static var current: Device? {
        if let choice, let d = all.first(where: { $0.uid == choice }) { return d }
        var id = AudioDeviceID(0)
        guard get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, &id) == noErr, id != 0 else { return nil }
        return device(id)
    }

    /// Points an engine's input at the chosen mic; with no choice it keeps following the system default.
    static func use(in engine: AVAudioEngine) {
        guard choice != nil, var id = current?.id, let unit = engine.inputNode.audioUnit else { return }
        AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size))
    }

    static func device(_ id: AudioDeviceID) -> Device? {
        var uid: Unmanaged<CFString>?, name: Unmanaged<CFString>?
        guard get(id, kAudioDevicePropertyDeviceUID, &uid) == noErr, get(id, kAudioObjectPropertyName, &name) == noErr,
              let uid, let name else { return nil }
        return Device(id: id, uid: uid.takeRetainedValue() as String, name: name.takeRetainedValue() as String)
    }

    /// Calls `changed` on the main queue whenever a mic is plugged in or out, or the system's default mic changes,
    /// so the menu and Settings show the mic that recording would really use.
    static func observe(_ changed: @escaping () -> Void) {
        for selector in [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDevices] {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { _, _ in changed() }
        }
    }

    static func get<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: inout T) -> OSStatus {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
    }
}

