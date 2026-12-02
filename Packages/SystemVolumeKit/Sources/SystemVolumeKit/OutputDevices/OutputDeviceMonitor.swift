import CoreAudio
import Dispatch
import Observation

/// Publishes the Mac's output devices and the current default output device.
///
/// Driven only by CoreAudio property listeners (device list, default output, service restart);
/// bursts are coalesced into one update and the HAL is read off the main thread. Observe the
/// properties with SwiftUI, `withObservationTracking`, or `Observations { monitor.defaultOutput }`.
/// Listeners are removed when the monitor is deallocated.
@MainActor
@Observable
public final class OutputDeviceMonitor {
    /// Visible devices that have at least one output stream, in CoreAudio order.
    public private(set) var devices: [AudioOutputDevice]
    /// The device the volume keys act on (`kAudioHardwarePropertyDefaultOutputDevice`).
    public private(set) var defaultOutput: AudioOutputDevice?

    @ObservationIgnored private var listener: SystemAudioListener?

    /// Reads the current state synchronously, then starts listening for changes.
    public init() {
        let initial = CoreAudioHardware.snapshot()
        devices = initial.devices
        defaultOutput = initial.defaultOutput

        // Deliveries go through the main queue (FIFO), so snapshots are applied in the order read.
        let listener = SystemAudioListener { [weak self] snapshot in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.apply(snapshot) }
            }
        }
        listener.activate()
        self.listener = listener
    }

    deinit {
        listener?.invalidate()
    }

    /// The connected device matching `preferred`, if any (see `PreferredOutputDevice.match(in:)`).
    public func device(matching preferred: PreferredOutputDevice) -> AudioOutputDevice? {
        preferred.match(in: devices)
    }

    /// True while the preferred device is connected and is the default output, i.e. while the
    /// volume keys should drive the speaker.
    public func isDefaultOutput(_ preferred: PreferredOutputDevice) -> Bool {
        guard let defaultOutput, let match = device(matching: preferred) else { return false }
        return match.uid == defaultOutput.uid
    }

    private func apply(_ snapshot: OutputDeviceSnapshot) {
        // Assign only on change so observers are not woken by no-op notifications.
        if devices != snapshot.devices { devices = snapshot.devices }
        if defaultOutput != snapshot.defaultOutput { defaultOutput = snapshot.defaultOutput }
    }
}
