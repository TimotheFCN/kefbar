import KEFKit
import SystemVolumeKit
import Testing

@testable import KEFbarCore

@Suite struct LivePolicyTests {
    let a = SpeakerSettings(identity: Fixtures.identity)
    let b = SpeakerSettings(identity: Fixtures.identity2)

    @Test func idleWhenNothingNeedsTheSpeakers() {
        #expect(LivePolicy.liveSpeakers(speakers: [a, b], activity: ActivityState(), keyTarget: nil).isEmpty)
    }

    @Test func panelOrSettingsMakeEverySpeakerLive() {
        #expect(LivePolicy.liveSpeakers(speakers: [a, b], activity: ActivityState(isPanelOpen: true), keyTarget: nil) == [a.id, b.id])
        #expect(LivePolicy.liveSpeakers(speakers: [a, b], activity: ActivityState(isSettingsOpen: true), keyTarget: nil) == [a.id, b.id])
    }

    @Test func keyTargetAloneIsLive() {
        #expect(LivePolicy.liveSpeakers(speakers: [a, b], activity: ActivityState(), keyTarget: b.id) == [b.id])
    }

    @Test func nothingIsLiveWhileAsleep() {
        let activity = ActivityState(isPanelOpen: true, isSettingsOpen: true, isAsleep: true)
        #expect(LivePolicy.liveSpeakers(speakers: [a, b], activity: activity, keyTarget: a.id).isEmpty)
    }
}

@Suite struct KeyRoutingTests {
    let device = PreferredOutputDevice(Fixtures.adapter)

    @Test func targetNeedsToggleDeviceAndDefaultOutput() {
        var speaker = SpeakerSettings(identity: Fixtures.identity, keyControlEnabled: true, outputDevice: device)
        #expect(KeyRouting.target(speakers: [speaker], isDefaultOutput: { $0 == device }) == speaker.id)
        #expect(KeyRouting.target(speakers: [speaker], isDefaultOutput: { _ in false }) == nil)
        speaker.keyControlEnabled = false
        #expect(KeyRouting.target(speakers: [speaker], isDefaultOutput: { _ in true }) == nil)
        speaker.keyControlEnabled = true
        speaker.outputDevice = nil
        #expect(KeyRouting.target(speakers: [speaker], isDefaultOutput: { _ in true }) == nil)
    }

    @Test func firstSpeakerWinsOnASharedDevice() {
        let first = SpeakerSettings(identity: Fixtures.identity, keyControlEnabled: true, outputDevice: device)
        let second = SpeakerSettings(identity: Fixtures.identity2, keyControlEnabled: true, outputDevice: device)
        #expect(KeyRouting.target(speakers: [first, second], isDefaultOutput: { _ in true }) == first.id)
    }
}

@Suite struct VolumeKeyHandlingTests {
    func press(
        _ key: VolumeKey, fine: Bool = false, repeat: Bool = false, level: Int, muted: Bool = false,
        availability: SpeakerAvailability = .on, maximum: Int = 100
    ) -> VolumeKeyResult {
        VolumeKeyHandling.handle(
            VolumeKeyEvent(key: key, isRepeat: `repeat`, isFineStep: fine), level: level, isMuted: muted,
            availability: availability, maximum: maximum)
    }

    @Test func upAndDownStepLikeMacOS() {
        // 100 / 16 = 6.25 per step: grid 0, 6, 13, 19, 25, 31...
        #expect(press(.up, level: 25).commands == [.setVolume(31)])
        #expect(press(.down, level: 25).commands == [.setVolume(19)])
        #expect(press(.up, fine: true, level: 25).commands == [.setVolume(27)])
    }

    @Test func stepsFollowTheUserMaximum() {
        // Maximum 64, fine steps of exactly one unit.
        #expect(press(.up, fine: true, level: 25, maximum: 64).commands == [.setVolume(26)])
        #expect(press(.down, fine: true, level: 26, maximum: 64).commands == [.setVolume(25)])
        #expect(press(.up, level: 0, maximum: 64).commands == [.setVolume(4)])
    }

    @Test func atTheLimitNothingIsSentButTheIndicatorShowsTheLock() {
        let result = press(.up, level: 60, maximum: 60)
        #expect(result.commands.isEmpty)
        #expect(result.indicator == .level(filledSegments: 16, fraction: 1, isMuted: false, isAtLimit: true))
    }

    @Test func noLockWithoutAUserLimit() {
        let result = press(.up, level: 100, maximum: 100)
        #expect(result.commands.isEmpty)
        #expect(result.indicator == .level(filledSegments: 16, fraction: 1, isMuted: false, isAtLimit: false))
    }

    @Test func atZeroDownStillShowsTheIndicator() {
        let result = press(.down, level: 0)
        #expect(result.commands.isEmpty)
        #expect(result.indicator == .level(filledSegments: 0, fraction: 0, isMuted: false, isAtLimit: false))
    }

    @Test func aboveTheLimitReadsAsFullAndIsNeverRaised() {
        // Set to 70 from the KEF app while the user's maximum is 60.
        let up = press(.up, level: 70, maximum: 60)
        #expect(up.commands.isEmpty)
        #expect(up.indicator == .level(filledSegments: 16, fraction: 1, isMuted: false, isAtLimit: true))
        let down = press(.down, level: 70, maximum: 60)
        #expect(down.commands == [.setVolume(56)])  // one step below the maximum (60 × 15/16 = 56.25)
    }

    @Test func muteToggles() {
        #expect(press(.mute, level: 25).commands == [.setMuted(true)])
        let unmute = press(.mute, level: 25, muted: true)
        #expect(unmute.commands == [.setMuted(false)])
        #expect(unmute.indicator == .level(filledSegments: 4, fraction: 0.25, isMuted: false, isAtLimit: false))
    }

    @Test func upWhileMutedUnmutesAndSteps() {
        let result = press(.up, level: 25, muted: true)
        #expect(result.commands == [.setVolume(31), .setMuted(false)])
        if case .level(_, _, let muted, _) = result.indicator { #expect(!muted) } else { Issue.record("no level") }
    }

    @Test func upWhileMutedAtTheLimitStillUnmutes() {
        #expect(press(.up, level: 60, muted: true, maximum: 60).commands == [.setMuted(false)])
    }

    @Test func unmutingAboveTheMaximumLowersTheLevelFirst() {
        // Level 70 set from the KEF app while muted; the user's maximum is 60.
        let up = press(.up, level: 70, muted: true, maximum: 60)
        #expect(up.commands == [.setVolume(60), .setMuted(false)])
        #expect(up.indicator == .level(filledSegments: 16, fraction: 1, isMuted: false, isAtLimit: true))
        #expect(press(.mute, level: 70, muted: true, maximum: 60).commands == [.setVolume(60), .setMuted(false)])
        // Staying muted doesn't touch a level above the maximum, except to step down from it.
        #expect(press(.down, level: 70, muted: true, maximum: 60).commands == [.setVolume(56)])
        #expect(press(.mute, level: 70, muted: false, maximum: 60).commands == [.setMuted(true)])
    }

    @Test func downWhileMutedStaysMuted() {
        let result = press(.down, level: 25, muted: true)
        #expect(result.commands == [.setVolume(19)])
        #expect(result.indicator == .level(filledSegments: 0, fraction: 0, isMuted: true, isAtLimit: false))
    }

    @Test func standbyIsUnavailableAndNeverWakes() {
        for key in [VolumeKey.up, .down, .mute] {
            let result = press(key, level: 25, availability: .standby)
            #expect(result.commands.isEmpty)
            #expect(result.indicator == .unavailable(.standby))
            #expect(!result.reconnect)
        }
    }

    @Test func unreachableAsksForAReconnect() {
        let result = press(.up, level: 25, availability: .unreachable)
        #expect(result.commands.isEmpty)
        #expect(result.indicator == .unavailable(.unreachable))
        #expect(result.reconnect)
    }

    @Test func connectingIsUnavailableWithoutReconnect() {
        let result = press(.up, level: 0, availability: .connecting)
        #expect(result.indicator == .unavailable(.connecting))
        #expect(!result.reconnect)
    }
}

@Suite struct SpeakerAvailabilityTests {
    @Test func derivesFromTheSnapshot() {
        #expect(SpeakerAvailability(SpeakerSnapshot(state: Fixtures.state(), status: .live, host: nil)) == .on)
        #expect(SpeakerAvailability(SpeakerSnapshot(state: Fixtures.state(isOn: false), status: .live, host: nil)) == .standby)
        #expect(SpeakerAvailability(SpeakerSnapshot(state: nil, status: .connecting, host: nil)) == .connecting)
        #expect(SpeakerAvailability(SpeakerSnapshot(state: nil, status: .idle, host: nil)) == .connecting)
        #expect(SpeakerAvailability(SpeakerSnapshot(state: Fixtures.state(), status: .unreachable(.timedOut), host: nil)) == .unreachable)
        // Commands still work while resynchronizing.
        #expect(SpeakerAvailability(SpeakerSnapshot(state: Fixtures.state(), status: .connecting, host: nil)) == .on)
    }
}

@Suite struct KeyStatusTests {
    let device = PreferredOutputDevice(Fixtures.adapter)

    func evaluate(
        _ speakers: [SpeakerSettings], target: String? = nil, availability: VolumeKeyCaptureAvailability = .available
    ) -> KeyStatus {
        KeyStatus.evaluate(
            speakers: speakers, names: [:], keyTarget: target, availability: availability,
            permissionSettingsName: "Device Control and Data Access", currentOutputName: "MacBook Pro Speakers")
    }

    @Test func cases() {
        let off = SpeakerSettings(identity: Fixtures.identity)
        let noDevice = SpeakerSettings(identity: Fixtures.identity, keyControlEnabled: true)
        let ready = SpeakerSettings(identity: Fixtures.identity, keyControlEnabled: true, outputDevice: device)
        #expect(evaluate([]) == .notSetUp)
        #expect(evaluate([off]) == .notSetUp)
        #expect(evaluate([noDevice]) == .needsOutputDevice(speakerName: "Living Room"))
        #expect(evaluate([ready]) == .otherOutput(currentOutputName: "MacBook Pro Speakers"))
        #expect(evaluate([ready], target: ready.id) == .active(speakerName: "Living Room"))
        #expect(evaluate([ready], target: ready.id, availability: .permissionRequired)
            == .permissionRequired(paneName: "Device Control and Data Access"))
        // The permission hint shows even before the output is selected.
        #expect(evaluate([ready], availability: .permissionRequired)
            == .permissionRequired(paneName: "Device Control and Data Access"))
        #expect(evaluate([off], availability: .permissionRequired) == .notSetUp)
    }
}
