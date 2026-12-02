import KEFKit
import SystemVolumeKit
import Testing

@testable import KEFbarCore

@MainActor
final class Harness {
    let store: InMemorySettingsStore
    let outputs: FakeOutputs
    let keys = FakeKeySource()
    let indicator = FakeIndicator()
    let factory = ClientFactory()
    let model: AppModel

    @MainActor final class ClientFactory {
        var clients: [String: FakeSpeaker] = [:]
        var nextState: SpeakerState? = Fixtures.state()
        func make(_ settings: SpeakerSettings) -> any SpeakerControlling {
            let client = FakeSpeaker(identity: settings.identity, state: nextState)
            clients[settings.id] = client
            return client
        }
    }

    init(speakers: [SpeakerSettings], defaultOutput: AudioOutputDevice? = Fixtures.builtIn) {
        store = InMemorySettingsStore(AppSettings(speakers: speakers))
        outputs = FakeOutputs(devices: [Fixtures.builtIn, Fixtures.adapter], defaultOutput: defaultOutput)
        let factory = factory
        model = AppModel(store: store, outputs: outputs, keySource: keys, indicator: indicator, makeClient: { factory.make($0) })
        model.start()
    }

    var nextState: SpeakerState? {
        get { factory.nextState }
        set { factory.nextState = newValue }
    }

    func client(_ identity: SpeakerIdentity = Fixtures.identity) -> FakeSpeaker { factory.clients[identity.id]! }
    var speaker: SpeakerModel { model.speakers[0] }

    func settle() async { await KEFbarCoreTests.settle(model.speakers) }

    func setDefaultOutput(_ device: AudioOutputDevice?) {
        outputs.defaultOutput = device
        model.outputsDidChange()  // the observation loop would call this too
    }

    func liveCalls(_ identity: SpeakerIdentity = Fixtures.identity) -> [Bool] {
        client(identity).calls.compactMap { if case .setLive(let live) = $0 { live } else { nil } }
    }
}

@Suite @MainActor struct AppModelLiveTests {
    static let mapped = SpeakerSettings(
        identity: Fixtures.identity, keyControlEnabled: true, outputDevice: PreferredOutputDevice(Fixtures.adapter))

    @Test func idleAtLaunchWhenTheMappedOutputIsNotSelected() async {
        let h = Harness(speakers: [Self.mapped])
        await h.settle()
        #expect(h.liveCalls().isEmpty)
        #expect(!h.keys.isStarted)
        #expect(h.model.keyTarget == nil)
    }

    @Test func panelAndSettingsMakeItLiveUntilBothClose() async {
        let h = Harness(speakers: [Self.mapped])
        h.model.setPanelOpen(true)
        h.model.setSettingsOpen(true)
        h.model.setPanelOpen(false)
        await h.settle()
        #expect(h.liveCalls() == [true])
        h.model.setSettingsOpen(false)
        await h.settle()
        #expect(h.liveCalls() == [true, false])
    }

    @Test func selectingTheMappedOutputStartsKeysAndLink() async {
        let h = Harness(speakers: [Self.mapped])
        h.setDefaultOutput(Fixtures.adapter)
        await h.settle()
        #expect(h.keys.isStarted)
        #expect(h.model.keyTarget == Self.mapped.id)
        #expect(h.liveCalls() == [true])
        h.setDefaultOutput(Fixtures.builtIn)
        await h.settle()
        #expect(!h.keys.isStarted)
        #expect(h.liveCalls() == [true, false])
    }

    @Test func disablingKeyControlStopsCapture() async {
        let h = Harness(speakers: [Self.mapped], defaultOutput: Fixtures.adapter)
        #expect(h.keys.isStarted)
        h.model.update(Self.mapped.id) { $0.keyControlEnabled = false }
        await h.settle()
        #expect(!h.keys.isStarted)
        #expect(h.liveCalls() == [true, false])
        #expect(h.store.settings.speakers[0].keyControlEnabled == false)
    }

    @Test func sleepDropsEverythingAndWakeResyncs() async {
        let h = Harness(speakers: [Self.mapped], defaultOutput: Fixtures.adapter)
        h.model.setPanelOpen(true)
        h.model.willSleep()
        await h.settle()
        #expect(h.liveCalls() == [true, false])
        h.model.didWake()
        await h.settle()
        #expect(h.liveCalls() == [true, false, true])
        #expect(h.client().calls.contains(.networkChanged))
    }

    @Test func networkChangesReachEveryClient() async {
        let h = Harness(speakers: [Self.mapped, SpeakerSettings(identity: Fixtures.identity2)])
        h.model.networkChanged()
        await h.settle()
        #expect(h.client().calls == [.networkChanged])
        #expect(h.client(Fixtures.identity2).calls == [.networkChanged])
    }

    @Test func refindsADeviceWhoseUIDChangedAndStoresTheNewOne() async {
        var moved = Fixtures.adapter
        moved.uid = "usb-adapter-other-port"
        let h = Harness(speakers: [Self.mapped])
        h.outputs.devices = [Fixtures.builtIn, moved]
        h.setDefaultOutput(moved)
        #expect(h.keys.isStarted)
        #expect(h.store.settings.speakers[0].outputDevice?.uid == "usb-adapter-other-port")
    }

    @Test func aLookalikeHeadsetIsNeitherControlledNorAdopted() async {
        // The adapter is unplugged; a headset with the same generic name and transport is selected.
        let headset = AudioOutputDevice(
            uid: "usb-headset", name: Fixtures.adapter.name, transportType: .usb, hasVolumeControl: true)
        let h = Harness(speakers: [Self.mapped])
        h.outputs.devices = [Fixtures.builtIn, headset]
        h.setDefaultOutput(headset)
        #expect(!h.keys.isStarted)
        #expect(h.model.keyTarget == nil)
        #expect(h.store.settings.speakers[0].outputDevice?.uid == Fixtures.adapter.uid)
    }
}

@Suite @MainActor struct AppModelKeyTests {
    static func mapped(maximum: Int = 100) -> SpeakerSettings {
        SpeakerSettings(
            identity: Fixtures.identity, maximumVolume: maximum, keyControlEnabled: true,
            outputDevice: PreferredOutputDevice(Fixtures.adapter))
    }

    @Test func keyPressSetsVolumeAndShowsIndicator() async {
        let h = Harness(speakers: [Self.mapped()], defaultOutput: Fixtures.adapter)
        await h.settle()
        h.model.handle(VolumeKeyEvent(key: .up))
        #expect(h.speaker.level == 31)  // optimistic, before the client answers
        h.model.handle(VolumeKeyEvent(key: .up))
        #expect(h.speaker.level == 38)  // computed from the optimistic level
        await h.settle()
        #expect(h.client().calls.filter { if case .setVolume = $0 { true } else { false } } == [.setVolume(31), .setVolume(38)])
        #expect(h.indicator.shown.count == 2)
        #expect(h.indicator.shown.last?.1 == "Living Room")
    }

    @Test func keysAreIgnoredWithoutATarget() async {
        let h = Harness(speakers: [Self.mapped()])
        h.model.handle(VolumeKeyEvent(key: .up))
        await h.settle()
        #expect(h.indicator.shown.isEmpty)
        #expect(h.client().calls.isEmpty)
    }

    @Test func limitIsRespectedAndShown() async {
        let h = Harness(speakers: [Self.mapped(maximum: 25)], defaultOutput: Fixtures.adapter)
        await h.settle()
        h.model.handle(VolumeKeyEvent(key: .up))
        await h.settle()
        #expect(!h.client().calls.contains { if case .setVolume = $0 { true } else { false } })
        #expect(h.indicator.last == .level(filledSegments: 16, fraction: 1, isMuted: false, isAtLimit: true))
    }

    @Test func muteKeyToggles() async {
        let h = Harness(speakers: [Self.mapped()], defaultOutput: Fixtures.adapter)
        await h.settle()
        h.model.handle(VolumeKeyEvent(key: .mute))
        #expect(h.speaker.isMuted)
        await h.settle()
        #expect(h.client().calls.contains(.setMuted(true)))
        h.model.handle(VolumeKeyEvent(key: .mute))
        await h.settle()
        #expect(h.client().calls.contains(.setMuted(false)))
        #expect(!h.speaker.isMuted)
    }

    @Test func standbyShowsUnavailableAndSendsNothing() async {
        let h = Harness(speakers: [Self.mapped()], defaultOutput: Fixtures.adapter)
        h.client().publish { $0.state?.isOn = false }
        await h.settle()
        h.model.handle(VolumeKeyEvent(key: .up))
        await h.settle()
        #expect(h.indicator.last == .unavailable(.standby))
        #expect(h.client().calls == [.setLive(true)])
    }

    @Test func unreachableReconnectsOncePerBurst() async {
        let h = Harness(speakers: [Self.mapped()], defaultOutput: Fixtures.adapter)
        await h.settle()
        h.client().publish { $0.status = .unreachable(.timedOut) }
        await h.settle()
        h.model.handle(VolumeKeyEvent(key: .up))
        h.model.handle(VolumeKeyEvent(key: .up, isRepeat: true))
        h.model.handle(VolumeKeyEvent(key: .up))
        await h.settle()
        #expect(h.indicator.last == .unavailable(.unreachable))
        #expect(h.client().calls.filter { $0 == .networkChanged }.count == 1)
    }

    @Test func keySourceStreamDrivesTheModel() async {
        let h = Harness(speakers: [Self.mapped()], defaultOutput: Fixtures.adapter)
        await h.settle()
        h.keys.continuation.yield(VolumeKeyEvent(key: .down))
        await h.settle()
        #expect(h.client().calls.contains(.setVolume(19)))
    }
}

@Suite @MainActor struct AppModelSettingsTests {
    @Test func aDeviceCannotBeSharedBetweenSpeakers() {
        let device = PreferredOutputDevice(Fixtures.adapter)
        let h = Harness(speakers: [
            SpeakerSettings(identity: Fixtures.identity, outputDevice: device),
            SpeakerSettings(identity: Fixtures.identity2),
        ])
        #expect(!h.model.setOutputDevice(device, for: Fixtures.identity2.id))
        #expect(h.model.settings[speaker: Fixtures.identity2.id]?.outputDevice == nil)
        #expect(h.model.speaker(using: device, except: Fixtures.identity2.id)?.id == Fixtures.identity.id)
        #expect(h.model.setOutputDevice(device, for: Fixtures.identity.id))
        #expect(h.model.setOutputDevice(nil, for: Fixtures.identity.id))
        #expect(h.model.setOutputDevice(device, for: Fixtures.identity2.id))
    }

    @Test func addingPairsThenStoresWithDefaults() async throws {
        let h = Harness(speakers: [])
        try await h.model.addSpeaker(DiscoveredSpeaker(identity: Fixtures.identity, host: "192.168.1.105"))
        #expect(h.client().calls.first == .pair)
        let stored = try #require(h.store.settings.speakers.first)
        #expect(stored.maximumVolume == 100)
        #expect(stored.keyControlEnabled)
        #expect(stored.hiddenControls.isEmpty)
        // The only USB output without volume control is suggested.
        #expect(stored.outputDevice?.uid == Fixtures.adapter.uid)
        #expect(h.model.speakers.map(\.id) == [Fixtures.identity.id])
    }

    @Test func noSuggestionWhenAmbiguous() async throws {
        let h = Harness(speakers: [])
        var second = Fixtures.adapter
        second.uid = "usb-2"
        h.outputs.devices.append(second)
        try await h.model.addSpeaker(DiscoveredSpeaker(identity: Fixtures.identity, host: "192.168.1.105"))
        #expect(h.store.settings.speakers.first?.outputDevice == nil)
    }

    @Test func failedPairingStoresNothing() async {
        let h = Harness(speakers: [])
        h.nextState = nil
        let found = DiscoveredSpeaker(identity: Fixtures.identity, host: "192.168.1.105")
        // Make the client fail as soon as it's created.
        let failing = FakeSpeaker(identity: Fixtures.identity, state: nil)
        failing.failCommands.store(true, ordering: .relaxed)
        let model = AppModel(
            store: h.store, outputs: h.outputs, keySource: h.keys, indicator: nil, makeClient: { _ in failing })
        model.start()
        await #expect(throws: KEFError.self) { try await model.addSpeaker(found) }
        #expect(model.speakers.isEmpty)
        #expect(h.store.settings.speakers.isEmpty)
    }

    @Test func removingStopsTheClient() async {
        let h = Harness(speakers: [SpeakerSettings(identity: Fixtures.identity)])
        h.model.setPanelOpen(true)
        await h.settle()
        let client = h.client()
        h.model.removeSpeaker(Fixtures.identity.id)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(client.calls.last == .setLive(false))
        #expect(h.model.speakers.isEmpty)
        #expect(h.store.settings.speakers.isEmpty)
    }

    @Test func speakerReportsAreRemembered() async {
        let h = Harness(speakers: [SpeakerSettings(identity: Fixtures.identity, lastHost: "10.0.0.2")])
        await h.settle()
        h.client().publish {
            $0.host = "192.168.1.200"
            $0.state?.name = "Salon"
            $0.state?.lastActiveSource = .tv
        }
        await h.settle()
        let stored = h.store.settings.speakers[0]
        #expect(stored.lastHost == "192.168.1.200")
        #expect(stored.identity.name == "Salon")
        #expect(stored.lastActiveSource == .tv)
        #expect(h.speaker.name == "Salon")
    }

    @Test func maximumIsClampedWhenEdited() {
        let h = Harness(speakers: [SpeakerSettings(identity: Fixtures.identity)])
        h.model.update(Fixtures.identity.id) { $0.maximumVolume = 0 }
        #expect(h.model.settings.speakers[0].maximumVolume == 1)
        #expect(h.speaker.settings.maximumVolume == 1)
    }

    @Test func noSaveWhenNothingChanged() {
        let h = Harness(speakers: [SpeakerSettings(identity: Fixtures.identity)])
        let before = h.store.saveCount
        h.model.update(Fixtures.identity.id) { $0.maximumVolume = 100 }
        #expect(h.store.saveCount == before)
    }
}

@Suite @MainActor struct SpeakerModelTests {
    func makeModel(maximum: Int = 100, volume: Int = 25) async -> (SpeakerModel, FakeSpeaker) {
        let client = FakeSpeaker(identity: Fixtures.identity, state: Fixtures.state(volume: volume), status: .live)
        let model = SpeakerModel(settings: SpeakerSettings(identity: Fixtures.identity, maximumVolume: maximum), client: client)
        await settle([model])
        return (model, client)
    }

    @Test func sliderNeverGoesAboveTheMaximum() async {
        let (model, client) = await makeModel(maximum: 60)
        model.setPercent(100)
        #expect(model.level == 60)
        model.setPercent(50)
        #expect(model.level == 30)
        await settle([model])
        #expect(client.calls == [.setVolume(60), .setVolume(30)])
    }

    @Test func aLevelAboveTheMaximumReadsAsFullAndIsNotTouchedByA100PercentDrag() async {
        let (model, client) = await makeModel(maximum: 60, volume: 70)
        #expect(model.percent == 100)
        model.setPercent(100)
        await settle([model])
        #expect(client.calls.isEmpty)
        model.setPercent(90)
        await settle([model])
        #expect(client.calls == [.setVolume(54)])
    }

    @Test func unmutingAboveTheMaximumLowersTheLevelBeforeTheUnmuteIsWritten() async {
        let client = FakeSpeaker(
            identity: Fixtures.identity, state: Fixtures.state(volume: 70, muted: true), status: .live,
            volumeWriteDelay: .milliseconds(60))
        let model = SpeakerModel(settings: SpeakerSettings(identity: Fixtures.identity, maximumVolume: 60), client: client)
        await settle([model])
        model.setMuted(false)  // the panel's slider or mute, not only the keys
        #expect(model.level == 60)
        await model.drain()
        #expect(client.calls == [.setVolume(60), .volumeWritten(60), .setMuted(false)])
    }

    @Test func keysUnmuteAfterTheirVolumeChangeLands() async {
        let h = Harness(speakers: [AppModelLiveTests.mapped], defaultOutput: Fixtures.adapter)
        h.model.update(Fixtures.identity.id) { $0.maximumVolume = 60 }
        await h.settle()
        h.client().publish { $0.state?.volume = 70; $0.state?.isMuted = true }
        await h.settle()
        h.model.handle(VolumeKeyEvent(key: .up))
        await h.settle()
        let commands = h.client().calls.filter {
            switch $0 { case .setVolume, .setMuted: true; default: false }
        }
        #expect(commands == [.setVolume(60), .setMuted(false)])
        #expect(h.indicator.last == .level(filledSegments: 16, fraction: 1, isMuted: false, isAtLimit: true))
    }

    @Test func dragsAreSentInOrder() async {
        let (model, client) = await makeModel()
        for level in 26...60 { model.setLevel(level) }
        #expect(model.level == 60)
        await settle([model])
        #expect(client.calls == (26...60).map { .setVolume($0) })
        #expect(model.state?.volume == 60)
    }

    @Test func staleSnapshotsDontBounceTheSlider() async {
        let (model, client) = await makeModel()
        model.overrideGracePeriod = .seconds(10)
        model.setLevel(40)
        client.publish { $0.state?.volume = 25 }  // a report from before the write
        await Task.yield()
        #expect(model.level == 40)
    }

    @Test func overrideEndsAfterTheGracePeriodWhenTheSpeakerDisagrees() async {
        let (model, client) = await makeModel()
        model.overrideGracePeriod = .milliseconds(30)
        model.setLevel(40)
        await settle([model])
        client.publish { $0.state?.volume = 33 }  // the speaker clamped it
        try? await Task.sleep(for: .milliseconds(80))
        #expect(model.level == 33)
    }

    @Test func failedMuteIsRevertedAndExplained() async {
        let (model, client) = await makeModel()
        client.failCommands.store(true, ordering: .relaxed)
        model.setMuted(true)
        #expect(model.isMuted)
        await settle([model])
        #expect(!model.isMuted)
        #expect(model.lastError != nil)
    }

    @Test func inputFromStandbyWakesOnThatInput() async {
        let (model, client) = await makeModel()
        client.publish { $0.state?.isOn = false; $0.state?.source = nil }
        await settle([model])
        model.select(.tv)
        #expect(model.pendingAction == .source(.tv))
        await settle([model])
        #expect(client.calls == [.setSource(.tv)])
        #expect(model.pendingAction == nil)
        #expect(model.availability == .on)
    }

    @Test func powerUsesTheLastInput() async {
        let (model, client) = await makeModel()
        model.setPower(on: false)
        await settle([model])
        model.togglePower()
        await settle([model])
        #expect(client.calls == [.setPower(false), .setPower(true)])
        #expect(model.state?.source == .optical)
    }
}
