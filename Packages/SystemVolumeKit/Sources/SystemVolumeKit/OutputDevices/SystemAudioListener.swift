import CoreAudio
import Dispatch

/// Listens to the CoreAudio system object for device list, default output and service restart
/// changes, coalesces bursts, reads a fresh snapshot off the main thread and hands it to `deliver`.
///
/// All mutable state is confined to `queue`: CoreAudio invokes the listener block on it, and
/// `activate()` / `invalidate()` hop onto it. That is why the `@unchecked Sendable` is sound.
final class SystemAudioListener: @unchecked Sendable {
    /// A hot-plug or a default-device switch fires several notifications within a few milliseconds.
    static let coalescingDelay: DispatchTimeInterval = .milliseconds(50)

    private static let selectors: [AudioObjectPropertySelector] = [
        kAudioHardwarePropertyDevices,
        kAudioHardwarePropertyDefaultOutputDevice,
        kAudioHardwarePropertyServiceRestarted,
    ]

    private let queue = DispatchQueue(label: "SystemVolumeKit.SystemAudioListener", qos: .userInitiated)
    private let deliver: @Sendable (OutputDeviceSnapshot) -> Void
    private var listenerBlock: AudioObjectPropertyListenerBlock?
    private var isRefreshScheduled = false

    init(deliver: @escaping @Sendable (OutputDeviceSnapshot) -> Void) {
        self.deliver = deliver
    }

    func activate() {
        queue.async { [self] in
            guard listenerBlock == nil else { return }
            addListeners()
            // Catch anything that changed between the caller's initial read and registration.
            scheduleRefresh()
        }
    }

    /// Removes the listeners. The pending blocks keep `self` alive until this has run.
    func invalidate() {
        queue.async { [self] in
            removeListeners()
        }
    }

    private func addListeners() {
        let block: AudioObjectPropertyListenerBlock = { [weak self] count, addresses in
            guard let self else { return }
            let selectors = UnsafeBufferPointer(start: addresses, count: Int(count)).map(\.mSelector)
            self.handle(selectors)
        }
        for selector in Self.selectors {
            var address = CoreAudioHardware.address(selector)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, block)
        }
        listenerBlock = block
    }

    private func removeListeners() {
        guard let block = listenerBlock else { return }
        for selector in Self.selectors {
            var address = CoreAudioHardware.address(selector)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, block)
        }
        listenerBlock = nil
    }

    private func handle(_ selectors: [AudioObjectPropertySelector]) {
        guard listenerBlock != nil else { return }
        if selectors.contains(kAudioHardwarePropertyServiceRestarted) {
            // coreaudiod restarted: every AudioObjectID may have changed, and registrations made
            // against the old server are not guaranteed to survive, so register again.
            removeListeners()
            addListeners()
        }
        scheduleRefresh()
    }

    private func scheduleRefresh() {
        guard !isRefreshScheduled else { return }
        isRefreshScheduled = true
        queue.asyncAfter(deadline: .now() + Self.coalescingDelay) { [self] in
            isRefreshScheduled = false
            guard listenerBlock != nil else { return }
            deliver(CoreAudioHardware.snapshot())
        }
    }
}
