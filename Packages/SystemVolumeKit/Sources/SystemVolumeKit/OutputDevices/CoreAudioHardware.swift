import AudioToolbox
import CoreAudio

/// What `OutputDeviceMonitor` publishes, read in one go.
struct OutputDeviceSnapshot: Equatable, Sendable {
    var devices: [AudioOutputDevice]
    var defaultOutput: AudioOutputDevice?
}

/// Thin, synchronous reads of the CoreAudio HAL. Safe to call from any thread.
enum CoreAudioHardware {
    static func snapshot() -> OutputDeviceSnapshot {
        let devices = deviceIDs().compactMap { outputDevice($0) }
        let defaultID = defaultOutputDeviceID()
        let defaultOutput = defaultID.flatMap { id in
            devices.first { $0.objectID == id } ?? outputDevice(id, includeHidden: true)
        }
        return OutputDeviceSnapshot(devices: devices, defaultOutput: defaultOutput)
    }

    static func deviceIDs() -> [AudioObjectID] {
        array(AudioObjectID(kAudioObjectSystemObject), address(kAudioHardwarePropertyDevices)) ?? []
    }

    /// `kAudioHardwarePropertyDefaultOutputDevice` is what the volume keys act on. The separate
    /// "system output" device (alerts, sound effects) is deliberately ignored.
    static func defaultOutputDeviceID() -> AudioObjectID? {
        let id: AudioObjectID? = scalar(
            AudioObjectID(kAudioObjectSystemObject), address(kAudioHardwarePropertyDefaultOutputDevice))
        return id == kAudioObjectUnknown ? nil : id
    }

    /// Returns nil for devices without output streams, hidden devices, and devices that vanished mid-read.
    static func outputDevice(_ id: AudioObjectID, includeHidden: Bool = false) -> AudioOutputDevice? {
        guard hasOutputStreams(id) else { return nil }
        if !includeHidden, let hidden: UInt32 = scalar(id, address(kAudioDevicePropertyIsHidden)), hidden != 0 {
            return nil
        }
        guard let uid = string(id, address(kAudioDevicePropertyDeviceUID)) else { return nil }
        let transport: UInt32 = scalar(id, address(kAudioDevicePropertyTransportType)) ?? kAudioDeviceTransportTypeUnknown
        return AudioOutputDevice(
            uid: uid,
            name: string(id, address(kAudioObjectPropertyName)) ?? uid,
            transportType: AudioTransportType(rawValue: transport),
            hasVolumeControl: hasSettableOutputVolume(id),
            objectID: id
        )
    }

    static func hasOutputStreams(_ id: AudioObjectID) -> Bool {
        var address = address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr && size > 0
    }

    /// Mirrors what the volume keys can act on: a settable scalar volume on the main element or on
    /// the preferred stereo channels, or the virtual main volume (`'vmvc'`, which the HAL answers
    /// directly on current macOS, so the deprecated AudioHardwareService calls are not needed).
    static func hasSettableOutputVolume(_ id: AudioObjectID) -> Bool {
        let scope = kAudioObjectPropertyScopeOutput
        var elements: [AudioObjectPropertyElement] = [kAudioObjectPropertyElementMain]
        if let stereo: [UInt32] = array(id, address(kAudioDevicePropertyPreferredChannelsForStereo, scope: scope)) {
            elements += stereo
        }
        let candidates = elements.map { address(kAudioDevicePropertyVolumeScalar, scope: scope, element: $0) }
            + [address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: scope)]
        return candidates.contains { isSettable(id, $0) }
    }

    @discardableResult
    static func setDefaultOutputDevice(_ id: AudioObjectID) -> OSStatus {
        var address = address(kAudioHardwarePropertyDefaultOutputDevice)
        var value = id
        return AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &value)
    }

    // MARK: - Property helpers

    static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func isSettable(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        guard AudioObjectHasProperty(id, &address) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(id, &address, &settable) == noErr && settable.boolValue
    }

    static func scalar<T: BitwiseCopyable>(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress) -> T? {
        var address = address
        var size = UInt32(MemoryLayout<T>.size)
        let pointer = UnsafeMutableRawPointer.allocate(byteCount: MemoryLayout<T>.size, alignment: MemoryLayout<T>.alignment)
        defer { pointer.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, pointer) == noErr,
              size == MemoryLayout<T>.size else { return nil }
        return pointer.load(as: T.self)
    }

    static func array<T: BitwiseCopyable>(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress) -> [T]? {
        var address = address
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr else { return nil }
        let capacity = Int(size) / MemoryLayout<T>.stride
        guard capacity > 0 else { return [] }
        return [T](unsafeUninitializedCapacity: capacity) { buffer, count in
            guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, buffer.baseAddress!) == noErr else {
                count = 0
                return
            }
            // The list can shrink between the size query and the read (hot-unplug).
            count = min(capacity, Int(size) / MemoryLayout<T>.stride)
        }
    }

    static func string(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress) -> String? {
        var address = address
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        // CoreAudio returns CFString properties retained (+1).
        return value?.takeRetainedValue() as String?
    }
}
